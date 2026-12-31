import Darwin
import Dispatch
import Foundation

/// Probes external executables and Git state for `am doctor`.
///
/// External process lookups are grouped here so `Doctor` can be tested
/// deterministically without depending on what happens to be installed on the
/// machine running the test suite.
struct ToolProbe: Sendable {
    struct CommandStatus: Equatable, Sendable {
        let resolvedPath: String
        let versionText: String?
        let version: SemanticVersion?
    }

    enum GitFileStatus: Equatable, Sendable {
        case tracked
        case ignored
        case notIgnored
    }

    enum GitInspection: Equatable, Sendable {
        case notAGitRepository
        case unavailable
        case inspected([String: GitFileStatus])
    }

    let probeCommand: @Sendable (_ command: String) -> CommandStatus?
    let inspectGitFiles: @Sendable (_ relativePaths: [String], _ projectRoot: String) -> GitInspection

    static let live = ToolProbe(
        probeCommand: { command in
            guard let resolved = ToolProbe.resolveExecutable(command) else { return nil }
            let result = ToolProbe.runProcess(executable: resolved, arguments: ["--version"], timeoutSeconds: 3.0)
            guard let result, !result.timedOut, result.status == 0 else {
                return CommandStatus(resolvedPath: resolved, versionText: nil, version: nil)
            }
            let firstLine = ToolProbe.firstNonEmptyLine(in: result.stdout)
                ?? ToolProbe.firstNonEmptyLine(in: result.stderr)
            let version = firstLine.flatMap(SemanticVersion.parse(from:))
            return CommandStatus(resolvedPath: resolved, versionText: firstLine, version: version)
        },
        inspectGitFiles: { relativePaths, projectRoot in
            guard let git = ToolProbe.resolveExecutable("git") else { return .unavailable }
            guard let inside = ToolProbe.runProcess(
                executable: git,
                arguments: ["-C", projectRoot, "rev-parse", "--is-inside-work-tree"],
                timeoutSeconds: 3.0
            ), !inside.timedOut, inside.status == 0,
                  inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            else {
                return .notAGitRepository
            }

            var statuses: [String: GitFileStatus] = [:]
            for path in relativePaths {
                guard let tracked = ToolProbe.runProcess(
                    executable: git,
                    arguments: ["-C", projectRoot, "ls-files", "--error-unmatch", "--", path],
                    timeoutSeconds: 3.0
                ), !tracked.timedOut else {
                    return .unavailable
                }
                if tracked.status == 0 {
                    statuses[path] = .tracked
                    continue
                }

                guard let ignored = ToolProbe.runProcess(
                    executable: git,
                    arguments: ["-C", projectRoot, "check-ignore", "-q", "--", path],
                    timeoutSeconds: 3.0
                ), !ignored.timedOut else {
                    return .unavailable
                }
                if ignored.status == 0 {
                    statuses[path] = .ignored
                } else if ignored.status == 1 {
                    statuses[path] = .notIgnored
                } else {
                    return .unavailable
                }
            }
            return .inspected(statuses)
        }
    )

    static func resolveExecutable(
        _ command: String,
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> String? {
        guard !command.isEmpty else { return nil }
        if command.contains("/") {
            return isExecutableRegularFile(atPath: command) ? command : nil
        }

        let pathValue = pathEnvironment ?? ""
        for segment in pathValue.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = segment.isEmpty ? "." : String(segment)
            let candidate = (directory as NSString).appendingPathComponent(command)
            if isExecutableRegularFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return access(path, X_OK) == 0
    }

    private struct ProcessOutput {
        let status: Int32
        let stdout: String
        let stderr: String
        let timedOut: Bool
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func set(_ data: Data) {
            lock.lock()
            storage = data
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: Double
    ) -> ProcessOutput? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        do {
            try process.run()
        } catch {
            return nil
        }

        let outBox = LockedData()
        let errBox = LockedData()
        let readGroup = DispatchGroup()

        let outFD = outPipe.fileHandleForReading.fileDescriptor
        let errFD = errPipe.fileHandleForReading.fileDescriptor

        return withExtendedLifetime((outPipe, errPipe)) {
            readGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                outBox.set(Self.readAll(fd: outFD))
                readGroup.leave()
            }

            readGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                errBox.set(Self.readAll(fd: errFD))
                readGroup.leave()
            }

            let waitResult = done.wait(timeout: .now() + timeoutSeconds)
            var timedOut = false
            if waitResult == .timedOut {
                timedOut = true
                process.terminate()
                if done.wait(timeout: .now() + 0.25) == .timedOut {
                    kill(process.processIdentifier, SIGKILL)
                    _ = done.wait(timeout: .now() + 0.25)
                }
            }

            readGroup.wait()

            return ProcessOutput(
                status: process.terminationStatus,
                stdout: String(decoding: outBox.get(), as: UTF8.self),
                stderr: String(decoding: errBox.get(), as: UTF8.self),
                timedOut: timedOut
            )
        }
    }

    private static func readAll(fd: Int32) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[..<count])
            } else if count == -1, errno == EINTR {
                continue
            } else {
                break
            }
        }
        return data
    }

    private static func firstNonEmptyLine(in text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}
