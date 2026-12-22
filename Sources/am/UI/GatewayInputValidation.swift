import Foundation

/// Validation messages for the gateway wizard's text inputs.
enum GatewayInputValidation {
    static func gatewayName(_ value: String, existing: [String]) -> String? {
        if value.isEmpty { return "Required" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        if value.rangeOfCharacter(from: allowed.inverted) != nil
            || !(value.first?.isLetter ?? false) && !(value.first?.isNumber ?? false)
        {
            return "Letters, digits, underscores and hyphens only (the menu and -g both use this)"
        }
        if Agent.officialAgent(forGatewayID: value) != nil {
            return "\"\(value)\" is reserved for official login"
        }
        if existing.contains(value) { return "There is already a gateway called \"\(value)\"" }
        return nil
    }

    static func baseURL(_ value: String) -> String? {
        if value.isEmpty { return "Required" }
        guard GatewayConnection.isValidBaseURL(value) else {
            return "Enter a full URL, for example https://api.example.com"
        }
        return nil
    }

    static func keyName(_ value: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        return value.rangeOfCharacter(from: allowed.inverted) != nil
            ? "Letters, digits, underscores, dots and hyphens only" : nil
    }
}
