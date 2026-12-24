import Darwin
import Foundation

enum ProjectFile {
    static func isRegularFile(atPath path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    /// Only absence permits a caller to start from an empty document.
    static func readIfPresent(_ file: String) throws -> Data? {
        do {
            return try Data(contentsOf: URL(fileURLWithPath: file))
        } catch {
            // A dangling symlink also gives ENOENT on read. Don't replace it.
            var info = stat()
            if (error as? CocoaError)?.code == .fileReadNoSuchFile,
               lstat(file, &info) == -1, errno == ENOENT { return nil }
            throw AgentMuxError(
                "Cannot read \(relativeToCurrentDirectory(file))",
                hint: "Check the file and its permissions. Nothing was overwritten."
            )
        }
    }

    /// Publish a complete file in one rename. Set permissions before any
    /// secret bytes are written, including during a rollback.
    static func write(_ data: Data, to file: String, mode: mode_t, createOnly: Bool) throws {
        let temp = file + ".\(UUID().uuidString).tmp"
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else { throw writeError(file, errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            let flags = createOnly ? UInt32(RENAME_EXCL) : 0
            guard renamex_np(temp, file, flags) == 0 else { throw writeError(file, errno) }
        } catch {
            unlink(temp)
            throw error
        }
    }

    private static func writeError(_ file: String, _ code: Int32) -> AgentMuxError {
        AgentMuxError("Cannot write \(relativeToCurrentDirectory(file))", hint: String(cString: strerror(code)))
    }
}
