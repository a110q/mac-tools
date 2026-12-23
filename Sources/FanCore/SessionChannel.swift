import CSMC
import Darwin
import Foundation

// Both sides use a bounded, newline-delimited protocol on the verified local socket.
public final class SessionChannel {
    public enum Read {
        case waiting, closed, message(String)
    }

    private let socket: Int32
    private var pending: [UInt8] = []
    private static let messageLimit = 1024

    public init(socket: Int32) {
        self.socket = socket
    }

    public func read() -> Read {
        var byte: UInt8 = 0
        while true {
            let count = recv(socket, &byte, 1, MSG_DONTWAIT)
            if count == 1 {
                if byte == 10 {
                    let message = String(bytes: pending, encoding: .utf8)
                    pending.removeAll(keepingCapacity: true)
                    return message.map(Read.message) ?? .closed
                }
                guard pending.count < Self.messageLimit else { return .closed }
                pending.append(byte)
            } else if count < 0 && errno == EINTR {
                continue
            } else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                return .waiting
            } else {
                return .closed
            }
        }
    }

    public func send(_ message: String) -> Bool {
        guard !message.utf8.contains(10), message.utf8.count <= Self.messageLimit else { return false }
        let frame = Array((message + "\n").utf8)
        return frame.withUnsafeBytes { bytes in
            Darwin.send(socket, bytes.baseAddress, bytes.count, MSG_DONTWAIT) == bytes.count
        }
    }
}

public extension FanControl {
    static func serve(socket: Int32) throws {
        try serve(channel: SessionChannel(socket: socket), run: run, restore: restoreAutomatic,
                  interrupted: { fan_stop_requested() != 0 })
    }

    internal static func serve(
        channel: SessionChannel,
        run: (_ targets: [Int], _ minutes: Int, _ nextPreset: () throws -> CoolingPreset?,
              _ stateChanged: (ManualControlState) throws -> Void, _ shouldStop: () -> Bool) throws -> String,
        restore: () throws -> Void,
        interrupted: @escaping () -> Bool,
        wait: () -> Void = { Thread.sleep(forTimeInterval: 0.05) }
    ) throws {
        guard !interrupted(), channel.send("ready") else { return }
        var lastFailure: (any Error)?
        while !interrupted() {
            switch channel.read() {
            case .waiting:
                wait()
            case .closed:
                if let lastFailure { throw lastFailure }
                return
            case .message(let message):
                let command = try ControlCommand(message)
                let result: Result<String, Error>
                switch command {
                case .stop, .preset:
                    // These may already be in flight when a manual run ends by itself.
                    continue
                case .automatic:
                    result = Result {
                        try restore()
                        return "已恢复系统自动"
                    }
                case .manual(let minutes, let targets):
                    var stopped = false
                    var connectionLost = false
                    var pendingPreset: CoolingPreset?
                    result = Result {
                        try run(targets, minutes, {
                            defer { pendingPreset = nil }
                            return pendingPreset
                        }, { state in
                            let payload = try JSONEncoder().encode(state)
                            guard channel.send("state " + String(decoding: payload, as: UTF8.self)) else {
                                connectionLost = true
                                throw FanError("调速连接已中断")
                            }
                        }, {
                            if stopped || interrupted() { return true }
                            switch channel.read() {
                            case .waiting: break
                            case .closed: connectionLost = true
                            case .message(let message):
                                switch try? ControlCommand(message) {
                                case .stop?: stopped = true
                                case .preset(let preset)?: pendingPreset = preset
                                default: connectionLost = true
                                }
                            }
                            return stopped || connectionLost
                        })
                    }
                    if connectionLost || interrupted() {
                        // Preserve a failed restoration even when the peer can no longer receive a reply.
                        _ = try result.get()
                        return
                    }
                }
                // A failed operation can be retried on the same connection. The next
                // manual run still requires fresh automatic and temperature readings.
                let reply: String
                switch result {
                case .success(let message):
                    lastFailure = nil
                    reply = "done " + message
                case .failure(let error):
                    lastFailure = error
                    reply = "error " + error.localizedDescription
                }
                guard channel.send(reply) else {
                    _ = try result.get()
                    return
                }
            }
        }
        if let lastFailure { throw lastFailure }
    }
}

private enum ControlCommand {
    case automatic, stop, preset(CoolingPreset), manual(Int, [Int])

    init(_ message: String) throws {
        let fields = message.split(separator: " ")
        switch fields.first {
        case "auto" where fields.count == 1: self = .automatic
        case "stop" where fields.count == 1: self = .stop
        case "preset" where fields.count == 2:
            guard let value = UInt8(fields[1]), let preset = CoolingPreset(rawValue: value) else {
                throw FanError("散热档位无效")
            }
            self = .preset(preset)
        case "manual" where fields.count >= 3:
            let targets = fields.dropFirst(2).compactMap { Int($0) }
            guard let minutes = Int(fields[1]), FanControl.durations.contains(minutes),
                  targets.count == fields.count - 2 else {
                throw FanError("目标转速或调速时长无效")
            }
            self = .manual(minutes, targets)
        default: throw FanError("无法识别调速指令")
        }
    }
}
