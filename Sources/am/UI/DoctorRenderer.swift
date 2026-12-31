import Foundation

/// Formats a `DoctorReport` for terminal output.
enum DoctorRenderer {
    static func render(_ report: DoctorReport) -> String {
        var lines: [String] = []

        if let header = report.projectHeader {
            lines.append(ansi.dim(header))
            lines.append("")
        }

        let nameWidth = report.allChecks.map(\.name.count).max() ?? 0
        let hintIndent = String(repeating: " ", count: 2 + 4 + 2 + nameWidth + 2)

        for section in report.sections {
            lines.append(ansi.bold(section.title))
            for check in section.checks {
                let badge = formatBadge(check.severity)
                let paddedName = check.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                let detail = check.severity == .info ? ansi.dim(check.detail) : check.detail
                lines.append("  \(badge)  \(paddedName)  \(detail)")
                if let hint = check.hint, !hint.isEmpty {
                    lines.append("\(hintIndent)\(ansi.dim(hint))")
                }
            }
            lines.append("")
        }

        lines.append(formatSummary(report))
        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatBadge(_ severity: DoctorReport.Severity) -> String {
        switch severity {
        case .ok: ansi.green("ok  ")
        case .info: ansi.dim("info")
        case .warn: ansi.yellow("warn")
        case .fail: ansi.red("fail")
        }
    }

    private static func formatSummary(_ report: DoctorReport) -> String {
        let errors = report.failureCount == 1 ? "1 error" : "\(report.failureCount) errors"
        let warnings = report.warningCount == 1 ? "1 warning" : "\(report.warningCount) warnings"
        let summary = "Summary: \(errors), \(warnings)"

        if report.hasFailures {
            return ansi.red(summary)
        }
        if report.warningCount > 0 {
            return ansi.yellow(summary)
        }
        return ansi.green(summary)
    }
}
