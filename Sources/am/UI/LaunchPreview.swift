import Foundation

/// Show the prepared launch without starting it or revealing key values.
func printDryRun(_ plan: LaunchPlan) {
    var lines: [String] = []

    if !plan.maskedEnvironment.isEmpty {
        lines.append(ansi.bold("env:"))
        for (key, value) in plan.maskedEnvironment.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(key) = \(value)")
        }
    }

    var words = [displayArgument(plan.command)]
    if let settings = plan.inlineSettings {
        lines.append(ansi.bold("--settings (passed inline; no file is written):"))
        lines.append(contentsOf: prettyJSON(settings).map { "  \($0)" })
        words += ["--settings", "<the JSON above>"]
    }
    words += plan.configuredArguments.map(displayArgument)
    words += plan.passthroughArguments.map(displayArgument)

    lines.append(ansi.bold("Command line:"))
    lines.append("  \(words.joined(separator: " "))")
    lines.append(ansi.dim("Nothing was started."))

    Terminal.write(lines.joined(separator: "\n") + "\n")
}

/// Preserve argument boundaries while keeping ordinary command words readable.
private func displayArgument(_ value: String) -> String {
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
    guard !value.isEmpty, value.rangeOfCharacter(from: safe.inverted) == nil else {
        return ShellCommand.quote(value)
    }
    return value
}

private func prettyJSON(_ raw: String) -> [String] {
    guard let data = raw.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data),
          let pretty = try? JSONSerialization.data(
              withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
          )
    else { return [raw] }
    return String(decoding: pretty, as: UTF8.self).components(separatedBy: "\n")
}
