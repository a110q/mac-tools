import CSMC
import Darwin
import FanCore
import Foundation

@MainActor
final class PrivilegedSession {
    private var listener: Int32 = -1
    private var connection: Int32 = -1
    private var channel: SessionChannel?
    private var directory: URL?
    private var socketURL: URL?
    private var process: Process?
    private var socketTask: Task<Void, Never>?

    func start(ready: @escaping @MainActor () -> Void,
               stateChanged: @escaping @MainActor (ManualControlState) -> Void,
               finished: @escaping @MainActor (Result<String, FanError>) -> Void,
               completed: @escaping @MainActor (Result<String, FanError>) -> Void) throws {
        guard process == nil, let helper = Bundle.main.url(forAuxiliaryExecutable: "FanSession"),
              FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw FanError("找不到调速组件，请打开完整的「方匣」应用")
        }
        var template = Array("/tmp/fan-workbench.XXXXXXXX".utf8CString)
        let path = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let base = buffer.baseAddress, mkdtemp(base) != nil else { return nil }
            return String(cString: base)
        }
        guard let path else { throw FanError("无法创建本地调速会话") }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        let socketURL = URL(fileURLWithPath: path + "/s")
        self.socketURL = socketURL
        listener = fan_socket_listen(socketURL.path)
        guard listener >= 0 else {
            stop()
            throw FanError("无法开启本地调速连接")
        }

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let fixedArguments = [helper.path, "session", socketURL.path, String(getuid()), String(getpid())]
        launcher.arguments = ["-e", Self.authorizationScript, "--"] + fixedArguments
        let output = Pipe()
        launcher.standardOutput = output
        launcher.standardError = output
        launcher.terminationHandler = { [weak self] process in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let result: Result<String, FanError>
            if process.terminationStatus == 0 {
                result = .success(text)
            } else if text.hasSuffix("(-128)") {
                result = .failure(FanError("已取消管理员授权"))
            } else {
                // osascript prefixes errors with a byte range and appends an error code.
                let detail = text.components(separatedBy: "execution error: ").last ?? text
                result = .failure(FanError(detail.isEmpty ? "调速组件无法运行" : detail))
            }
            Task { @MainActor [weak self] in
                self?.stop()
                self?.process = nil
                completed(result)
            }
        }
        do {
            try launcher.run()
        } catch {
            stop()
            throw FanError("无法打开 macOS 授权窗口，\(error.localizedDescription)")
        }
        process = launcher
        socketTask = Task { [weak self] in
            var sawReady = false
            while !Task.isCancelled, let self {
                if listener >= 0 {
                    let accepted = fan_socket_accept_root(listener)
                    if accepted >= 0 {
                        connection = accepted
                        channel = SessionChannel(socket: accepted)
                        close(listener)
                        listener = -1
                    }
                }
                if let channel {
                    switch channel.read() {
                    case .waiting: break
                    case .message("ready") where !sawReady:
                        sawReady = true
                        ready()
                    case .message(let message) where sawReady && message.hasPrefix("state "):
                        guard let state = try? JSONDecoder().decode(ManualControlState.self, from: Data(message.dropFirst(6).utf8)) else {
                            stop()
                            return
                        }
                        stateChanged(state)
                    case .message(let message) where sawReady && message.hasPrefix("done "):
                        finished(.success(String(message.dropFirst(5))))
                    case .message(let message) where sawReady && message.hasPrefix("error "):
                        finished(.failure(FanError(String(message.dropFirst(6)))))
                    case .message, .closed:
                        stop()
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func send(_ message: String) -> Bool {
        channel?.send(message) == true
    }

    func stop() {
        socketTask?.cancel()
        socketTask = nil
        if listener >= 0 { close(listener); listener = -1 }
        channel = nil
        if connection >= 0 { close(connection); connection = -1 }
        if let socketURL { _ = unlink(socketURL.path) }
        if let directory { _ = rmdir(directory.path) }
        socketURL = nil
        directory = nil
    }

    private static let authorizationScript = """
        on run argv
            set commandText to "exec"
            repeat with arg in argv
                set commandText to commandText & " " & quoted form of (contents of arg)
            end repeat
            do shell script commandText with administrator privileges
        end run
        """
}
