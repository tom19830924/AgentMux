/// Structured outcome of a read-only `am doctor` environment and project check.
struct DoctorReport: Equatable, Sendable {
    enum Severity: Int, Equatable, Comparable, Sendable {
        case ok
        case info
        case warn
        case fail

        static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct Check: Equatable, Sendable {
        let severity: Severity
        let name: String
        let detail: String
        let hint: String?

        init(severity: Severity, name: String, detail: String, hint: String? = nil) {
            self.severity = severity
            self.name = name
            self.detail = detail
            self.hint = hint
        }
    }

    struct Section: Equatable, Sendable {
        let title: String
        let checks: [Check]
    }

    let projectHeader: String?
    let sections: [Section]

    var allChecks: [Check] {
        sections.flatMap(\.checks)
    }

    var failureCount: Int {
        allChecks.filter { $0.severity == .fail }.count
    }

    var warningCount: Int {
        allChecks.filter { $0.severity == .warn }.count
    }

    var hasFailures: Bool {
        failureCount > 0
    }
}
