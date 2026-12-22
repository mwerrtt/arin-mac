import AppKit

/// Runs every self-test from the command line, in the signed and sandboxed app:
///
///     "dist/Arın.app/Contents/MacOS/Arin" --self-test
///
/// Asks for nothing, prints codes only and ends with an error code when a check
/// does not pass.
enum SelfTestCommand {
    static var isRequested: Bool { CommandLine.arguments.contains("--self-test") }

    @MainActor static func run() {
        Task {
            let report = await LocalSelfTestEngine().start().report
            FileHandle.standardOutput.write(Data((summary(report) + "\n").utf8))
            exit(report.allPassed && report.cleanedUp ? EXIT_SUCCESS : EXIT_FAILURE)
        }
    }

    static func summary(_ report: SelfTestReport) -> String {
        var lines = report.results.map { result -> String in
            let outcome = switch result.outcome {
            case .passed: "passed"
            case .cancelled: "cancelled"
            case let .failed(failure): "FAILED \(failure.reason.rawValue): \(failure.detail)"
            }
            return "  \(result.id.area.rawValue) \(result.id.rawValue): \(outcome)"
        }
        let passed = report.results.filter { $0.outcome == .passed }.count
        lines.insert("self-test: \(passed) of \(report.results.count) passed", at: 0)
        lines.append("  temporary files removed: \(report.cleanedUp ? "yes" : "NO")")
        return lines.joined(separator: "\n")
    }
}
