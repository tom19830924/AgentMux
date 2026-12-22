import Foundation

struct ClaudeProjectSettings {
    let text: String
    let parsed: [String: Any]

    var baseURL: String? { (parsed["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] as? String }
    var apiKeyHelper: String? { parsed["apiKeyHelper"] as? String }
}

/// Read local settings without changing formatting or treating an invalid file as empty.
func readClaudeProjectSettings(at file: String) throws -> ClaudeProjectSettings? {
    guard let data = try ProjectFile.readIfPresent(file) else { return nil }
    let text = String(decoding: data, as: UTF8.self)

    guard let object = try? JSONSerialization.jsonObject(with: data),
          let parsed = object as? [String: Any]
    else {
        throw AgentMuxError(
            "\(relativeToCurrentDirectory(file)) is not a JSON object",
            hint: "Fix it by hand first; am will not overwrite a file it cannot read"
        )
    }
    if let env = parsed["env"], !(env is [String: Any]) {
        throw AgentMuxError(
            "\(relativeToCurrentDirectory(file)) has an \"env\" that is not an object",
            hint: "Fix it by hand first; am will not overwrite a file it cannot read"
        )
    }
    return ClaudeProjectSettings(text: text, parsed: parsed)
}

/// A planned update of the editor's two gateway settings. Building the edit
/// does not write the file. Applying it verifies the original content first.
struct ClaudeExtensionEdit {
    let clearedHelper: String?
    private let text: String
    private let original: ClaudeProjectSettings?
    private let file: String

    init(existing: ClaudeProjectSettings?, baseURL: String, keyName: String?, file: String) throws {
        guard let withURL = JSONTextEdit.setString(
            baseURL, at: ["env", "ANTHROPIC_BASE_URL"], in: existing?.text ?? "{\n}\n"
        ) else { throw cannotEdit(file) }

        let helper: String?
        let previousHelper = existing?.apiKeyHelper
        if let keyName {
            helper = extensionSecretHelperCommand(name: keyName)
            clearedHelper = nil
        } else if baseURL.isEmpty || previousHelper.map(isAgentMuxExtensionHelper) == true {
            // Official login overrides inherited helpers. A keyless third-party
            // gateway only clears a helper previously written by AgentMux.
            helper = ""
            clearedHelper = previousHelper.flatMap { $0.isEmpty ? nil : $0 }
        } else {
            helper = nil
            clearedHelper = nil
        }

        if let helper {
            guard let withHelper = JSONTextEdit.setString(helper, at: ["apiKeyHelper"], in: withURL)
            else { throw cannotEdit(file) }
            text = withHelper
        } else {
            text = withURL
        }
        original = existing
        self.file = file
    }

    func apply() throws {
        // Claude may record a permission decision while the menu is open.
        guard try ProjectFile.readIfPresent(file) == original.map({ Data($0.text.utf8) }) else {
            throw AgentMuxError(
                "\(relativeToCurrentDirectory(file)) changed during setup",
                hint: "Nothing was written. Run am extension again to use the latest settings."
            )
        }
        try writeVerifiedSettings(text, over: original?.parsed, to: file)
    }
}

private func cannotEdit(_ file: String) -> AgentMuxError {
    AgentMuxError(
        "Could not place the settings in \(relativeToCurrentDirectory(file))",
        hint: "Nothing was written. Add \"apiKeyHelper\" and \"env\" by hand, "
            + "then run this again to fill them in"
    )
}

/// Writes the edited text, but only once it has proved that the edit changed
/// nothing it was not asked to change.
///
/// Editing JSON as text is how the file keeps its layout, and it is also how a
/// subtle mistake could drop a member or break a nesting. Comparing what the
/// two documents say — apart from the two keys that are ours — turns that
/// class of mistake into a refusal instead of a damaged file.
func writeVerifiedSettings(_ text: String, over before: [String: Any]?, to file: String) throws {
    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
          let parsed = object as? [String: Any]
    else { throw verificationFailed(file) }

    if let before, !sameApartFromOurs(before, parsed) {
        throw verificationFailed(file)
    }

    try FileManager.default.createDirectory(
        atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true
    )
    if before == nil {
        try ProjectFile.write(Data(text.utf8), to: file, mode: 0o600, createOnly: true)
    } else {
        try Data(text.utf8).write(to: URL(fileURLWithPath: file), options: .atomic)
    }
}

private func verificationFailed(_ file: String) -> AgentMuxError {
    AgentMuxError(
        "The edit to \(relativeToCurrentDirectory(file)) would have changed something else",
        hint: "Nothing was written. This is a bug in am; please report the file's shape"
    )
}

/// Both documents with `apiKeyHelper` and `env.ANTHROPIC_BASE_URL` removed.
private func sameApartFromOurs(_ before: [String: Any], _ after: [String: Any]) -> Bool {
    func stripped(_ object: [String: Any]) -> NSDictionary {
        var copy = object
        copy["apiKeyHelper"] = nil
        if var env = copy["env"] as? [String: Any] {
            env["ANTHROPIC_BASE_URL"] = nil
            copy["env"] = env.isEmpty ? nil : env
        }
        return copy as NSDictionary
    }
    return stripped(before) == stripped(after)
}
