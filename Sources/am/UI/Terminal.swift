import Darwin
import Foundation

enum Key: Equatable {
    case up
    case down
    case cancel
    case ignored
    case byte(UInt8)
}

enum Terminal {
    static var isInteractive: Bool {
        isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
    }

    /// Settings to restore from the signal handler, which `defer` cannot reach.
    /// A handler may only touch async-signal-safe state, so these are plain
    /// globals rather than anything that locks.
    private nonisolated(unsafe) static var savedTermios = termios()
    private nonisolated(unsafe) static var savedTermiosIsValid = false
    private nonisolated(unsafe) static var handlerInstalled = false

    /// Ctrl-C arrives as a signal, which unwinds nothing: without this the
    /// process would die mid-prompt and leave the terminal in raw mode, where
    /// the shell no longer echoes what the user types.
    private static let restoreOnSignal: @convention(c) (Int32) -> Void = { signalNumber in
        if Terminal.savedTermiosIsValid {
            tcsetattr(STDIN_FILENO, TCSANOW, &Terminal.savedTermios)
        }
        Terminal.restoreCursor()
        // Die of the original signal, so the exit status still says "interrupted".
        signal(signalNumber, SIG_DFL)
        raise(signalNumber)
    }

    /// Restoring a cursor is best effort if the terminal has disconnected.
    private static func restoreCursor() {
        _ = ansi.showCursorBytes.withUnsafeBufferPointer {
            Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count)
        }
    }

    private static func applying<T>(
        _ configure: (inout termios) -> Void, _ body: () throws -> T
    ) throws -> T {
        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0 else { throw CancelledError() }

        savedTermios = original
        savedTermiosIsValid = true
        if !handlerInstalled {
            _ = ansi.showCursorBytes
            handlerInstalled = true
            signal(SIGINT, restoreOnSignal)
            signal(SIGTERM, restoreOnSignal)
        }

        defer {
            var restore = original
            tcsetattr(STDIN_FILENO, TCSANOW, &restore)
            savedTermiosIsValid = false
        }
        var changed = original
        configure(&changed)
        guard tcsetattr(STDIN_FILENO, TCSANOW, &changed) == 0 else { throw CancelledError() }
        return try body()
    }

    /// Runs `body` with the terminal in raw mode.
    ///
    /// The original settings come back through `defer` on every ordinary path,
    /// and through the signal handler when the process is killed outright.
    static func withRawMode<T>(_ body: () throws -> T) throws -> T {
        try applying({ raw in
            raw.c_lflag &= ~(UInt(ECHO) | UInt(ICANON))
            raw.c_cc.16 = 1  // VMIN: block until at least one byte
            raw.c_cc.17 = 0  // VTIME: no timeout
        }, {
            defer { restoreCursor() }
            return try body()
        })
    }

    /// Reads a secret, drawing one dot per character: the length shows, the
    /// value does not. Raw mode is what makes the substitution possible —
    /// with the terminal's own echo there is nothing to replace.
    ///
    /// `prefix` is reprinted on every redraw, since erasing a character means
    /// clearing the whole line. The key handling itself lives in `SecretEntry`,
    /// where it can be tested without a terminal.
    static func readSecret(prompt: String, redrawing prefix: String) throws -> String {
        try withRawMode {
            write(prompt)
            var entry = SecretEntry()
            while true {
                let key = readKey()
                if key == .cancel { throw CancelledError() }
                guard case .byte(let byte) = key else { continue }
                switch entry.feed(byte) {
                case let .done(value):
                    return value
                case .cancelled:
                    throw CancelledError()
                case .waiting:
                    let dots = String(repeating: "•", count: entry.maskLength)
                    write(ansi.clearLine + prefix + ansi.dim(dots))
                }
            }
        }
    }

    static func readKey() -> Key {
        guard let first = readByte() else { return .cancel }
        switch first {
        case 0x03, 0x04: return .cancel  // Ctrl-C, Ctrl-D
        case 0x1B: return readEscapeSequence()
        default: return .byte(first)
        }
    }

    /// Esc by itself cancels. CSI and SS3 sequences (including application-mode
    /// arrows and modified keys) must be consumed as a unit, even if ignored.
    private static func readEscapeSequence() -> Key {
        let timeout: Int32 = 100  // milliseconds between bytes of an escape sequence
        guard let second = readByte(timeout: timeout), second == 0x5B || second == 0x4F else {
            return .cancel
        }
        // Bound malformed sequences as well as the wait for each byte.
        for _ in 0..<64 {
            guard let byte = readByte(timeout: timeout) else { return .cancel }
            switch byte {
            case 0x41: return .up
            case 0x42: return .down
            case 0x40...0x7E: return .ignored         // another final byte
            case 0x20...0x3F: continue                // parameters or intermediates
            default: return .cancel
            }
        }
        return .cancel
    }

    private static func readByte(timeout: Int32? = nil) -> UInt8? {
        var byte: UInt8 = 0
        while true {
            if let timeout {
                var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                guard poll(&input, 1, timeout) > 0, input.revents & Int16(POLLIN) != 0 else { return nil }
            }
            let count = read(STDIN_FILENO, &byte, 1)
            if count == 1 { return byte }
            guard count == -1, errno == EINTR else { return nil }
        }
    }

    static func write(_ text: String) {
        // A terminal can disconnect while a prompt is being drawn.
        try? FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
    }
}

/// ANSI sequences and colours. Colour is dropped when the output is not a
/// terminal, or when NO_COLOR is set.
enum ansi {
    static let enabled: Bool =
        isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil

    static let hideCursor = "\u{1B}[?25l"
    static let showCursorBytes: [UInt8] = Array("\u{1B}[?25h".utf8)
    static let clearLine = "\u{1B}[2K\r"
    static func up(_ count: Int) -> String { count > 0 ? "\u{1B}[\(count)A" : "" }

    private static func wrap(_ code: String, _ text: String) -> String {
        enabled ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    static func bold(_ text: String) -> String { wrap("1", text) }
    static func dim(_ text: String) -> String { wrap("2", text) }
    static func red(_ text: String) -> String { wrap("31", text) }
    static func green(_ text: String) -> String { wrap("32", text) }
    static func yellow(_ text: String) -> String { wrap("33", text) }
    static func cyan(_ text: String) -> String { wrap("36", text) }
}
