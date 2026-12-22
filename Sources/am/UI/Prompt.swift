struct Choice<Value: Equatable> {
    let value: Value
    let label: String
    var hint: String?

    init(value: Value, label: String, hint: String? = nil) {
        self.value = value
        self.label = label
        self.hint = hint
    }
}

func gatewayChoice<Value: Equatable>(_ gateway: Gateway, value: Value) -> Choice<Value> {
    let label = gateway.displayName == gateway.id ? gateway.id : "\(gateway.displayName) (\(gateway.id))"
    let agents = gateway.agents.keys.sorted().joined(separator: ", ")
    return Choice(value: value, label: label, hint: agents.isEmpty ? "No agents set up yet" : agents)
}

/// The questions the add wizard asks, behind a protocol so the flow can be
/// driven by a script in tests instead of a terminal.
protocol Prompter {
    func intro(_ message: String)
    func outro(_ message: String)
    func select<Value: Equatable>(_ message: String, _ choices: [Choice<Value>], initial: Value?) throws -> Value
    func text(_ message: String, placeholder: String?, defaultValue: String?,
              validate: ((String) -> String?)?) throws -> String
    func password(_ message: String) throws -> String
    /// A line of plain output — not a question, but part of what the command
    /// told the user, so it goes through the same surface a test can watch.
    func note(_ message: String)
}

extension Prompter {
    func note(_ message: String) { Terminal.write(message) }
}

extension Prompter {
    func select<Value: Equatable>(_ message: String, _ choices: [Choice<Value>]) throws -> Value {
        try select(message, choices, initial: nil)
    }

    func text(_ message: String, placeholder: String? = nil, defaultValue: String? = nil,
              validate: ((String) -> String?)? = nil) throws -> String {
        try text(message, placeholder: placeholder, defaultValue: defaultValue, validate: validate)
    }
}

struct TerminalPrompter: Prompter {
    func intro(_ message: String) {
        Terminal.write("\(ansi.cyan("┌"))  \(ansi.bold(message))\n\(ansi.cyan("│"))\n")
    }

    func outro(_ message: String) {
        Terminal.write("\(ansi.cyan("└"))  \(message)\n")
    }

    func select<Value: Equatable>(_ message: String, _ choices: [Choice<Value>], initial: Value?) throws -> Value {
        guard !choices.isEmpty else { throw AgentMuxError("Nothing to choose from") }
        var index = choices.firstIndex { $0.value == initial } ?? 0

        let chosen: Value? = try Terminal.withRawMode {
            Terminal.write("\(ansi.cyan("◆"))  \(message)\n")
            Terminal.write(ansi.hideCursor)
            render(choices, selected: index, first: true)
            while true {
                switch Terminal.readKey() {
                case .up:
                    index = (index - 1 + choices.count) % choices.count
                    render(choices, selected: index, first: false)
                case .down:
                    index = (index + 1) % choices.count
                    render(choices, selected: index, first: false)
                case .byte(0x6B):  // k
                    index = (index - 1 + choices.count) % choices.count
                    render(choices, selected: index, first: false)
                case .byte(0x6A):  // j
                    index = (index + 1) % choices.count
                    render(choices, selected: index, first: false)
                case .byte(0x0D), .byte(0x0A):
                    return choices[index].value
                case .cancel:
                    return nil
                default:
                    continue
                }
            }
        }

        guard let chosen else { throw CancelledError() }
        // Collapse the menu to a single line showing what was picked.
        Terminal.write(ansi.up(choices.count + 1))
        for _ in 0...choices.count { Terminal.write(ansi.clearLine + "\n") }
        Terminal.write(ansi.up(choices.count + 1))
        Terminal.write("\(ansi.green("✔"))  \(message) \(ansi.dim("·")) \(choices[index].label)\n")
        return chosen
    }

    private func render<Value: Equatable>(_ choices: [Choice<Value>], selected: Int, first: Bool) {
        if !first { Terminal.write(ansi.up(choices.count)) }
        for (offset, choice) in choices.enumerated() {
            let marker = offset == selected ? ansi.cyan("❯") : " "
            let label = offset == selected ? ansi.bold(choice.label) : choice.label
            let hint = choice.hint.map { " \(ansi.dim($0))" } ?? ""
            Terminal.write("\(ansi.clearLine)\(marker) \(label)\(hint)\n")
        }
    }

    func text(_ message: String, placeholder: String?, defaultValue: String?,
              validate: ((String) -> String?)?) throws -> String
    {
        while true {
            let suffix = placeholder.map { " \(ansi.dim("(\($0))"))" } ?? ""
            Terminal.write("\(ansi.cyan("◆"))  \(message)\(suffix)\n\(ansi.cyan("│"))  ")
            guard let line = readLine(strippingNewline: true) else { throw CancelledError() }

            let value = line.isEmpty ? (defaultValue ?? "") : line
            if let problem = validate?(value) {
                Terminal.write("\(ansi.red("▲"))  \(problem)\n")
                continue
            }
            return value
        }
    }

    func password(_ message: String) throws -> String {
        let prefix = "\(ansi.cyan("│"))  "
        while true {
            let line = try Terminal.readSecret(prompt: "\(ansi.cyan("◆"))  \(message)\n\(prefix)", redrawing: prefix)
            Terminal.write("\n")
            if line.isEmpty {
                Terminal.write("\(ansi.red("▲"))  Required\n")
                continue
            }
            return line
        }
    }
}
