import AppKit

struct FinderTrash: Sendable {
    let authorize: @Sendable () async throws -> Void
    let move: @Sendable (URL) async throws -> Void

    static let live = FinderTrash(authorize: {
        // Finish the potentially long consent prompt before rechecking the original and its running state.
        let status = await Task.detached(priority: .userInitiated) {
            let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            return AEDeterminePermissionToAutomateTarget(finder.aeDesc, kCoreEventClass, kAEMove, true)
        }.value
        try check(status)
    }, move: { url in
        try Task.checkCancellation()
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, url.path]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // The script emits only a numeric status. Neither its output nor a missing source proves success.
        let status: Int32? = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { child in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: child.terminationStatus == 0 ? Int32(value) : nil)
            }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
        guard let status else { throw ApplicationUninstaller.Problem.unverified }
        try check(status)
    })

    static func check(_ status: OSStatus) throws {
        switch status {
        case noErr: return
        case OSStatus(errAETimeout): throw ApplicationUninstaller.Problem.unverified
        default: throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    // Fixed Finder command. The app path is data, never interpolated shell or AppleScript source.
    static let script = """
        on run argv
            try
                set targetApp to POSIX file (item 1 of argv) as alias
                with timeout of 180 seconds
                    tell application id "com.apple.finder" to move targetApp to trash
                end timeout
                return 0
            on error number codeNumber
                return codeNumber
            end try
        end run
        """
}
