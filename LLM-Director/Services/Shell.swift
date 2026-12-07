import Foundation
import Darwin

/// Thread-safe byte accumulator used while reading process pipes.
nonisolated final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) {
        lock.lock(); storage.append(data); lock.unlock()
    }

    var value: Data {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

/// Small helpers for running command-line tools without blocking the UI.
nonisolated enum Shell {
    struct Result: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var combined: String { stdout + (stderr.isEmpty ? "" : "\n" + stderr) }
        var succeeded: Bool { status == 0 }
    }

    /// The PATH a login shell would see (GUI apps launched from Finder get a minimal PATH).
    static let loginPATH: String = {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-c", "printf '%s' \"$PATH\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return defaultPATH }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return defaultPATH }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? defaultPATH : value + ":" + defaultPATH
    }()

    static let defaultPATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// Environment for child processes: the user's environment plus a login-shell PATH.
    static func environment(adding extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = loginPATH
        for (key, value) in extra { env[key] = value }
        return env
    }

    /// Runs a command to completion, capturing output. Returns nil if it could not be started.
    @concurrent
    static func run(_ executable: URL,
                    _ arguments: [String],
                    environment extra: [String: String] = [:],
                    timeout: TimeInterval = 20) async -> Result? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result?, Never>) in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment(adding: extra)
            let outPipe = Pipe(), errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            process.standardInput = FileHandle.nullDevice

            let out = LockedData(), err = LockedData()
            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { out.append(data) }
            }
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { err.append(data) }
            }
            process.terminationHandler = { proc in
                // Give the readability handlers a moment to drain the pipes.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: Result(
                        status: proc.terminationStatus,
                        stdout: String(decoding: out.value, as: UTF8.self),
                        stderr: String(decoding: err.value, as: UTF8.self)))
                }
            }
            do {
                try process.run()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// Quotes an argument for display in a copyable command line.
    static func quote(_ arg: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=@,+%"))
        if !arg.isEmpty && arg.unicodeScalars.allSatisfy({ safe.contains($0) }) { return arg }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func commandLine(_ executable: URL, _ args: [String]) -> String {
        ([executable.path] + args).map(quote).joined(separator: " ")
    }

    /// True when nothing is listening on the given TCP port on the loopback interface.
    static func isPortFree(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result != 0
    }

    static func firstFreePort(startingAt start: Int, excluding: Set<Int> = []) -> Int {
        var port = start
        while port < start + 200 {
            if !excluding.contains(port) && isPortFree(port) { return port }
            port += 1
        }
        return start
    }
}

nonisolated enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
