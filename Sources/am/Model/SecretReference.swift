import Foundation

/// One reference in a template, with its range in the original string.
struct SecretReference {
    private static let marker = "${secret:"

    let name: String
    let range: Range<String.Index>

    static func template(for name: String) -> String {
        marker + name + "}"
    }

    /// Also matches unfinished references, which must be refused in argv.
    static func containsMarker(in raw: String) -> Bool {
        raw.contains(marker)
    }

    /// Find the next reference without looking up its value.
    static func first(in raw: Substring) throws -> SecretReference? {
        guard let opening = raw.range(of: marker) else { return nil }
        guard let closing = raw[opening.upperBound...].firstIndex(of: "}") else {
            throw AgentMuxError("A ${secret:...} reference in the config is never closed")
        }
        return SecretReference(
            name: String(raw[opening.upperBound..<closing]),
            range: opening.lowerBound..<raw.index(after: closing)
        )
    }

    /// Names referenced by `${secret:...}` inside a template, without resolving them.
    static func names(in raw: String) -> [String] {
        var result: [String] = []
        var rest = Substring(raw)
        // Retain the complete references even if a later one is unfinished.
        while let reference = try? first(in: rest) {
            result.append(reference.name)
            rest = rest[reference.range.upperBound...]
        }
        return result
    }

    /// The name in a value that is exactly one secret reference, e.g. `${secret:key}`.
    static func wholeName(in raw: String) -> String? {
        guard let reference = try? first(in: raw[...]),
              reference.range == raw.startIndex..<raw.endIndex,
              !reference.name.isEmpty, !reference.name.contains("{")
        else { return nil }
        return reference.name
    }
}
