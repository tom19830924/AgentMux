enum SecretMenuOption: Equatable {
    case reuse(String)
    case new
    case noKey
}

/// The key name the gateway will reference and an optional value to store
/// once the command has been confirmed.
struct SecretDecision {
    let name: String?
    let pending: (name: String, value: String)?
}

func chooseSecret(
    gatewayID: String, catalog: SecretCatalog, ui: Prompter,
    initial: SecretMenuOption = .new, newNameOnly: Bool = false
) throws -> SecretDecision {
    var choices: [Choice<SecretMenuOption>] = catalog.entries.map { entry in
        let label = initial == .reuse(entry.name) ? "Keep \(entry.name)" : "Reuse \(entry.name)"
        return Choice(value: .reuse(entry.name), label: label,
                      hint: entry.isStored ? "Stored" : "Referenced, but has no value yet")
    }
    choices.append(Choice(value: .new, label: "Enter a new key"))
    choices.append(Choice(value: .noKey, label: "No key needed"))

    switch try ui.select("Which key?", choices, initial: initial) {
    case .noKey:
        return SecretDecision(name: nil, pending: nil)
    case .reuse(let name):
        return SecretDecision(name: name, pending: nil)
    case .new:
        let knownNames = Set(catalog.entries.map(\.name))
        var defaultName = "\(gatewayID)_key"
        if newNameOnly {
            var suffix = 2
            while knownNames.contains(defaultName) {
                defaultName = "\(gatewayID)_key_\(suffix)"
                suffix += 1
            }
        }
        let name = try ui.text(
            "Name for this key (the key name inside secrets.json)",
            placeholder: defaultName, defaultValue: defaultName
        ) { name in
            if newNameOnly, knownNames.contains(name) {
                return "This key name is already in use. Choose a new name or use am key set."
            }
            return GatewayInputValidation.keyName(name)
        }
        let value = try ui.password("Paste the value for \(name)")
        return SecretDecision(name: name, pending: (name: name, value: value))
    }
}
