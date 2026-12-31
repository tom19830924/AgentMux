/// A comparable `major.minor.patch` version number parsed from CLI `--version` output.
struct SemanticVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Extracts the first `major.minor[.patch]` sequence found in `text`.
    /// A two-part version such as `jq-1.7` is normalized with `patch = 0`.
    static func parse(from text: String) -> SemanticVersion? {
        let bytes = Array(text.utf8)
        var index = 0

        while index < bytes.count {
            if isDigit(bytes[index]) {
                let precededByNumberOrDot = index > 0
                    && (isDigit(bytes[index - 1]) || bytes[index - 1] == UInt8(ascii: "."))
                if !precededByNumberOrDot, let parsed = parseAt(bytes, start: index) {
                    return parsed.version
                }
                while index < bytes.count, isDigit(bytes[index]) {
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return nil
    }

    private static func parseAt(_ bytes: [UInt8], start: Int) -> (version: SemanticVersion, nextIndex: Int)? {
        guard let (major, afterMajor) = readInt(bytes, from: start),
              afterMajor < bytes.count, bytes[afterMajor] == UInt8(ascii: "."),
              let (minor, afterMinor) = readInt(bytes, from: afterMajor + 1)
        else {
            return nil
        }

        if afterMinor < bytes.count, bytes[afterMinor] == UInt8(ascii: "."),
           let (patch, afterPatch) = readInt(bytes, from: afterMinor + 1)
        {
            return (SemanticVersion(major: major, minor: minor, patch: patch), afterPatch)
        }

        return (SemanticVersion(major: major, minor: minor, patch: 0), afterMinor)
    }

    private static func readInt(_ bytes: [UInt8], from start: Int) -> (Int, Int)? {
        var index = start
        var value = 0
        var count = 0

        while index < bytes.count, isDigit(bytes[index]) {
            let digit = Int(bytes[index] - UInt8(ascii: "0"))
            let (multiplied, mulOverflow) = value.multipliedReportingOverflow(by: 10)
            let (added, addOverflow) = multiplied.addingReportingOverflow(digit)
            guard !mulOverflow, !addOverflow else { return nil }
            value = added
            count += 1
            index += 1
        }

        return count > 0 ? (value, index) : nil
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }
}
