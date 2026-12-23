import CSMC
import Darwin
import FanCore
import Foundation

func main() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["status"] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(HardwareReading.read()), as: UTF8.self))
        return
    }
    guard arguments.count == 4, arguments[0] == "session",
          let owner = uid_t(arguments[2]), owner != 0, let pid = pid_t(arguments[3]), pid > 1 else {
        throw FanError("用法：FanSession status（监测）或通过方匣操作")
    }
    guard geteuid() == 0 else { throw FanError("调整风扇需要 macOS 管理员授权") }
    guard fan_install_stop_signals() == 0 else { throw FanError("无法启用退出保护") }
    let connection = fan_socket_connect(arguments[1], owner, pid)
    guard connection >= 0 else { throw FanError("方匣已退出或连接验证失败") }
    defer { close(connection) }
    let lock = open("/var/run/local.fanworkbench.session", O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, 0o600)
    guard lock >= 0 else { throw FanError("无法打开风扇会话锁") }
    defer { close(lock) }
    var info = stat()
    guard fstat(lock, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
          info.st_uid == 0, info.st_nlink == 1, info.st_mode & 0o077 == 0,
          flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw FanError("另一个方匣调速会话正在运行，或会话锁无法验证")
    }
    try FanControl.serve(socket: connection)
}

do {
    try main()
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
