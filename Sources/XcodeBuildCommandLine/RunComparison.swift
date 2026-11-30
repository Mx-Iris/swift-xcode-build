import Foundation
package import System
import XcodeBuild

/// Reads back the reports that runs saved.
package struct SavedReports: Sendable {
    package var location: RunArtifactsLocation
    package var resultBundleReader: ResultBundleReader

    package init(location: RunArtifactsLocation, resultBundleReader: ResultBundleReader = ResultBundleReader()) {
        self.location = location
        self.resultBundleReader = resultBundleReader
    }

    /// The report of the run a command line names (see ``RunArtifactsLocation/resolve(_:)``),
    /// with its timing read from the result bundle when asked for and not saved.
    package func report(_ reference: String, readsTiming: Bool = false) async throws -> ActionReport {
        let run = try location.resolve(reference)
        guard let data = FileManager.default.contents(atPath: run.reportPath.string) else {
            throw RunReferenceError.noSavedReport(run: run.name)
        }
        var report = try ActionReport(savedJSON: data)
        if readsTiming && report.timing == nil {
            await resultBundleReader.addTiming(to: &report)
        }
        return report
    }

    /// The report of the latest run before `report` with the same action
    /// and scheme, which is what comparing with it makes sense against.
    package func previousReport(before report: ActionReport, readsTiming: Bool = false) async throws -> ActionReport {
        let runs = try location.runs()
        let earlierRuns = runs.firstIndex { $0.name == report.runName }.map { Array(runs[..<$0]) } ?? runs.filter { $0.name != report.runName }
        for run in earlierRuns.reversed() {
            guard let data = FileManager.default.contents(atPath: run.reportPath.string),
                var candidate = try? ActionReport(savedJSON: data),
                candidate.kind == report.kind, candidate.scheme == report.scheme
            else {
                continue
            }
            if readsTiming && candidate.timing == nil {
                await resultBundleReader.addTiming(to: &candidate)
            }
            return candidate
        }
        throw RunReferenceError.noEarlierRun(run: report.runName)
    }
}

/// What changed from one run to another.
package struct RunComparison: Sendable, Hashable {
    /// A target's task time in each run, `nil` where the run's timing doesn't list it.
    package struct TargetChange: Sendable, Hashable {
        package var name: String
        package var olderSeconds: Double?
        package var newerSeconds: Double?

        package init(name: String, olderSeconds: Double?, newerSeconds: Double?) {
            self.name = name
            self.olderSeconds = olderSeconds
            self.newerSeconds = newerSeconds
        }
    }

    package var older: ActionReport
    package var newer: ActionReport

    /// Errors of the older run that the newer one doesn't have.
    package var fixedErrors: [ReportedIssue]

    /// Errors of the newer run that the older one didn't have.
    package var newErrors: [ReportedIssue]

    package var goneWarnings: [ReportedIssue]
    package var newWarnings: [ReportedIssue]

    /// Tests that fail in the newer run and didn't in the older one.
    package var nowFailingTests: [TestFailure]

    /// Tests that failed in the older run and don't in the newer one, which ran tests.
    package var nowPassingTests: [String]

    /// The targets of either run's timing, the slowest first; empty without both timings.
    package var targetChanges: [TargetChange]

    /// Compares two runs. An error or warning is the same in both when its
    /// message and file are; its line may have moved.
    package init(older: ActionReport, newer: ActionReport) {
        self.older = older
        self.newer = newer
        func key(_ issue: ReportedIssue) -> String {
            issue.message + "\u{0}" + (issue.location?.path.string ?? "")
        }
        func missing(_ issues: [ReportedIssue], from others: [ReportedIssue]) -> [ReportedIssue] {
            let otherKeys = Set(others.map(key))
            return issues.filter { !otherKeys.contains(key($0)) }
        }
        fixedErrors = missing(older.errors, from: newer.errors)
        newErrors = missing(newer.errors, from: older.errors)
        goneWarnings = missing(older.warnings, from: newer.warnings)
        newWarnings = missing(newer.warnings, from: older.warnings)
        let olderFailing = Set(older.testFailures.map(\.identifier))
        let newerFailing = Set(newer.testFailures.map(\.identifier))
        var seenNowFailing = Set<String>()
        nowFailingTests = newer.testFailures.filter { !olderFailing.contains($0.identifier) && seenNowFailing.insert($0.identifier).inserted }
        if newer.tests != nil {
            var seen = Set<String>()
            nowPassingTests = older.testFailures.map(\.identifier).filter { !newerFailing.contains($0) && seen.insert($0).inserted }
        } else {
            nowPassingTests = []
        }
        if let olderTiming = older.timing, let newerTiming = newer.timing {
            let olderSeconds = Dictionary(olderTiming.slowestTargets.map { ($0.name, $0.taskSeconds) }, uniquingKeysWith: { first, _ in first })
            let newerSeconds = Dictionary(newerTiming.slowestTargets.map { ($0.name, $0.taskSeconds) }, uniquingKeysWith: { first, _ in first })
            let names = Set(olderSeconds.keys).union(newerSeconds.keys)
            targetChanges = names
                .map { TargetChange(name: $0, olderSeconds: olderSeconds[$0], newerSeconds: newerSeconds[$0]) }
                .sorted { left, right in
                    let leftLargest = max(left.olderSeconds ?? 0, left.newerSeconds ?? 0)
                    let rightLargest = max(right.olderSeconds ?? 0, right.newerSeconds ?? 0)
                    return (leftLargest, right.name) > (rightLargest, left.name)
                }
                .prefix(BuildTiming.listedCount)
                .map { $0 }
        } else {
            targetChanges = []
        }
    }
}

/// The two forms of a comparison.
package struct RunComparisonRenderer: Sendable {
    /// Paths inside it are shown relative to it in the text form.
    package var workingDirectory: FilePath?

    package init(workingDirectory: FilePath? = nil) {
        self.workingDirectory = workingDirectory
    }

    package func text(_ comparison: RunComparison) -> String {
        let older = comparison.older
        let newer = comparison.newer
        var lines = [
            "older: " + describeRun(older),
            "newer: " + describeRun(newer),
            "duration: " + change(older.duration, newer.duration),
            "errors: \(older.errors.count) → \(newer.errors.count)",
        ]
        lines += comparison.fixedErrors.map { "  fixed: " + describe($0) }
        lines += comparison.newErrors.map { "  new: " + describe($0) }
        lines.append("warnings: \(older.warningCount) → \(newer.warningCount)")
        lines += comparison.newWarnings.map { "  new: " + describe($0) }
        lines += comparison.goneWarnings.map { "  gone: " + describe($0) }
        if older.tests != nil || newer.tests != nil {
            lines.append("tests: \(describeTests(older.tests)) → \(describeTests(newer.tests))")
            lines += comparison.nowFailingTests.map { failure in
                var line = "  now failing: \(failure.identifier): "
                if let location = failure.location {
                    line += location.displayText(relativeTo: workingDirectory) + ": "
                }
                return line + (failure.failureText.split(separator: "\n").first.map(String.init) ?? "")
            }
            lines += comparison.nowPassingTests.map { "  now passing: \($0)" }
        }
        if !comparison.targetChanges.isEmpty {
            lines.append("target task time:")
            lines += comparison.targetChanges.map { target in
                "  \(target.name): \(describe(seconds: target.olderSeconds)) → \(describe(seconds: target.newerSeconds))"
                    + difference(target.olderSeconds, target.newerSeconds)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    package func json(_ comparison: RunComparison) throws -> String {
        try ActionReportRenderer.encode(RunComparisonJSON(comparison))
    }

    private func describeRun(_ report: ActionReport) -> String {
        let outcome: String = switch report.terminationStatus {
        case .exited(0): "SUCCEEDED"
        case .exited(let status): "FAILED (exit \(status))"
        case .signaled(let signal): "INTERRUPTED (signal \(signal))"
        }
        return "\(report.runName) · \(report.scheme) · \(report.destination.displayName) · \(outcome)"
    }

    private func describeTests(_ tests: TestCounts?) -> String {
        guard let tests else {
            return "none"
        }
        return "\(tests.passed) passed, \(tests.failed) failed"
    }

    private func describe(_ issue: ReportedIssue) -> String {
        var text = ""
        if let location = issue.location {
            text += SourceLocation.displayPath(location.path, relativeTo: workingDirectory) + ": "
        }
        return text + (issue.message.split(separator: "\n").first.map(String.init) ?? "")
    }

    private func change(_ older: Duration, _ newer: Duration) -> String {
        let olderSeconds = seconds(older)
        let newerSeconds = seconds(newer)
        return "\(ActionReportRenderer.describe(older)) → \(ActionReportRenderer.describe(newer))" + difference(olderSeconds, newerSeconds)
    }

    private func describe(seconds: Double?) -> String {
        seconds.map { ActionReportRenderer.describe(seconds: $0) } ?? "–"
    }

    /// ` (+1.2s)` or ` (-3.4s)`, when both are known.
    private func difference(_ older: Double?, _ newer: Double?) -> String {
        guard let older, let newer else {
            return ""
        }
        let delta = newer - older
        let sign = delta < 0 ? "-" : "+"
        return " (\(sign)\(ActionReportRenderer.describe(seconds: abs(delta))))"
    }

    private func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// The JSON form of a comparison.
struct RunComparisonJSON: Encodable {
    struct Run: Encodable {
        var run: String
        var action: String
        var scheme: String
        var succeeded: Bool
        var exitStatus: Int32
        var durationSeconds: Double
    }

    struct Issues: Encodable {
        var gone: [ActionReportJSON.Issue]
        var new: [ActionReportJSON.Issue]
    }

    struct Tests: Encodable {
        var nowFailing: [ActionReportJSON.Failure]
        var nowPassing: [String]
    }

    struct Target: Encodable {
        var name: String
        var olderSeconds: Double?
        var newerSeconds: Double?

        private enum CodingKeys: String, CodingKey {
            case name, olderSeconds, newerSeconds
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(olderSeconds, forKey: .olderSeconds)
            try container.encode(newerSeconds, forKey: .newerSeconds)
        }
    }

    var schemaVersion = ActionReportRenderer.schemaVersion
    var older: Run
    var newer: Run
    var errors: Issues
    var warnings: Issues
    var tests: Tests
    var targets: [Target]

    init(_ comparison: RunComparison) {
        func run(_ report: ActionReport) -> Run {
            let json = ActionReportJSON(report: report, listsWarnings: false)
            return Run(
                run: report.runName,
                action: json.action,
                scheme: json.scheme,
                succeeded: json.succeeded,
                exitStatus: json.exitStatus,
                durationSeconds: json.durationSeconds
            )
        }
        older = run(comparison.older)
        newer = run(comparison.newer)
        errors = Issues(gone: comparison.fixedErrors.map(ActionReportJSON.Issue.init), new: comparison.newErrors.map(ActionReportJSON.Issue.init))
        warnings = Issues(gone: comparison.goneWarnings.map(ActionReportJSON.Issue.init), new: comparison.newWarnings.map(ActionReportJSON.Issue.init))
        tests = Tests(nowFailing: comparison.nowFailingTests.map(ActionReportJSON.Failure.init), nowPassing: comparison.nowPassingTests)
        targets = comparison.targetChanges.map {
            Target(
                name: $0.name,
                olderSeconds: $0.olderSeconds.map(ActionReportJSON.Timing.rounded),
                newerSeconds: $0.newerSeconds.map(ActionReportJSON.Timing.rounded)
            )
        }
    }
}
