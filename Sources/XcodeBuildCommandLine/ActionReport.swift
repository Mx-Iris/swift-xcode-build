import Foundation
package import System
package import XcodeBuild

/// An error or warning as the report shows it.
package struct ReportedIssue: Sendable, Hashable {
    package var message: String
    package var location: SourceLocation?
    package var targetName: String?

    package init(message: String, location: SourceLocation? = nil, targetName: String? = nil) {
        self.message = message
        self.location = location
        self.targetName = targetName
    }

    package init(_ issue: ResultIssue) {
        self.init(message: issue.message, location: issue.sourceURL.flatMap(SourceLocation.init(sourceURL:)), targetName: issue.targetName)
    }

    /// Whether this is the placeholder xcodebuild records when it fails
    /// before building anything, such as "xcodebuild encountered an error (65)".
    package var isGenericXcodebuildFailure: Bool {
        location == nil && message.hasPrefix("xcodebuild encountered an error")
    }

    /// Whether this is xcodebuild's note that a test run stopped because its build failed.
    var isTestingCancelledNotice: Bool {
        location == nil && message == "Testing cancelled because the build failed."
    }

    /// Whether the issue is in the temporary file of a macro expansion
    /// rather than in a source file.
    var isInMacroExpansion: Bool {
        guard let path = location?.path else {
            return false
        }
        return path.string.contains("/swift-generated-sources/") && path.lastComponent?.string.hasPrefix("@__swiftmacro_") == true
    }

    /// The issues without exact repeats, without the copies of an issue
    /// that a macro expansion reports where the macro is also used, and
    /// without xcodebuild's notes that say nothing the others don't.
    static func withoutNoise(_ issues: [ReportedIssue]) -> [ReportedIssue] {
        var seen = Set<ReportedIssue>()
        let unique = issues.filter { seen.insert($0).inserted && !$0.isGenericXcodebuildFailure }
        let messagesOutsideMacros = Set(unique.filter { !$0.isInMacroExpansion }.map(\.message))
        let kept = unique.filter { !($0.isInMacroExpansion && messagesOutsideMacros.contains($0.message)) }
        if kept.contains(where: { !$0.isTestingCancelledNotice }) {
            return kept.filter { !$0.isTestingCancelledNotice }
        }
        return kept
    }
}

/// The part of the log a report shows when nothing else explains a failure.
package enum LogExcerpt: Sendable, Hashable {
    /// The lines that contain `error:`, such as `xcodebuild: error: …`.
    case errorLines([String])

    /// The last lines that aren't blank.
    case lastLines([String])

    package var lines: [String] {
        switch self {
        case .errorLines(let lines), .lastLines(let lines):
            lines
        }
    }
}

/// How many tests ran and how they ended.
package struct TestCounts: Sendable, Hashable {
    package var total: Int
    package var passed: Int
    package var failed: Int
    package var skipped: Int
    package var expectedFailures: Int

    package init(total: Int, passed: Int, failed: Int, skipped: Int, expectedFailures: Int) {
        self.total = total
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.expectedFailures = expectedFailures
    }
}

/// What a build or test run did, as the command reports it.
package struct ActionReport: Sendable, Hashable {
    package var kind: ActionKind
    package var scheme: String
    package var configuration: String?
    package var destination: ResolvedDestination
    package var terminationStatus: XcodeBuildTerminationStatus
    package var duration: Duration
    package var errors: [ReportedIssue]
    package var warnings: [ReportedIssue]

    /// Warnings and analyzer warnings, as the result bundle counts them.
    package var warningCount: Int

    /// `nil` for builds and for test runs that recorded no test results.
    package var tests: TestCounts?
    package var testFailures: [TestFailure]

    /// `nil` when xcodebuild wrote no result bundle.
    package var resultBundlePath: FilePath?
    package var logPath: FilePath

    /// Lines of the log, shown when the report has nothing else to explain a failure.
    package var logExcerpt: LogExcerpt?

    /// Things the reader should know that aren't xcodebuild's diagnostics,
    /// such as a result bundle that could not be read.
    package var notices: [String]

    package init(
        kind: ActionKind,
        scheme: String,
        configuration: String?,
        destination: ResolvedDestination,
        terminationStatus: XcodeBuildTerminationStatus,
        duration: Duration,
        errors: [ReportedIssue] = [],
        warnings: [ReportedIssue] = [],
        warningCount: Int = 0,
        tests: TestCounts? = nil,
        testFailures: [TestFailure] = [],
        resultBundlePath: FilePath? = nil,
        logPath: FilePath,
        logExcerpt: LogExcerpt? = nil,
        notices: [String] = []
    ) {
        self.kind = kind
        self.scheme = scheme
        self.configuration = configuration
        self.destination = destination
        self.terminationStatus = terminationStatus
        self.duration = duration
        self.errors = errors
        self.warnings = warnings
        self.warningCount = warningCount
        self.tests = tests
        self.testFailures = testFailures
        self.resultBundlePath = resultBundlePath
        self.logPath = logPath
        self.logExcerpt = logExcerpt
        self.notices = notices
    }

    package var succeeded: Bool {
        terminationStatus.isSuccess
    }

    /// The status the command exits with: xcodebuild's, or 128 plus the
    /// signal that ended it, the way a shell reports it.
    package var exitStatus: Int32 {
        switch terminationStatus {
        case .exited(let status):
            status
        case .signaled(let signal):
            128 + signal
        }
    }
}

/// The two forms of a report: lines of text for people and agents, or JSON.
package struct ActionReportRenderer: Sendable {
    /// The version of the JSON form; changes whenever its fields do.
    package static let schemaVersion = 1

    /// Whether to list every warning (`--warnings`) rather than count them.
    package var listsWarnings: Bool

    /// Paths inside it are shown relative to it in the text form.
    package var workingDirectory: FilePath?

    package init(listsWarnings: Bool = false, workingDirectory: FilePath? = nil) {
        self.listsWarnings = listsWarnings
        self.workingDirectory = workingDirectory
    }

    /// The report as lines of text, ending with a line break.
    package func text(_ report: ActionReport) -> String {
        var lines = [statusLine(report)]
        for error in report.errors {
            lines.append("error: " + describe(error))
        }
        if listsWarnings {
            lines += report.warnings.map { "warning: " + describe($0) }
        } else if report.warningCount > 0 {
            lines.append("warnings: \(report.warningCount) (pass --warnings to list them)")
        }
        if let tests = report.tests {
            var counts = ["\(tests.passed) passed", "\(tests.failed) failed", "\(tests.skipped) skipped"]
            if tests.expectedFailures > 0 {
                counts.append("\(tests.expectedFailures) expected failures")
            }
            lines.append("tests: " + counts.joined(separator: ", "))
        }
        for failure in report.testFailures {
            var line = "failed: \(failure.identifier): "
            if let location = failure.location {
                line += location.displayText(relativeTo: workingDirectory) + ": "
            }
            lines.append(line + indentContinuationLines(failure.failureText))
        }
        for notice in report.notices {
            lines.append("note: " + indentContinuationLines(notice))
        }
        switch report.logExcerpt {
        case .errorLines(let excerpt):
            lines.append("errors in the log:")
            lines += excerpt.map { "  " + $0 }
        case .lastLines(let excerpt):
            lines.append("last lines of the log:")
            lines += excerpt.map { "  " + $0 }
        case nil:
            break
        }
        if let resultBundlePath = report.resultBundlePath {
            lines.append("result: " + resultBundlePath.string)
        }
        lines.append("log: " + report.logPath.string)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The report as a JSON object, ending with a line break.
    package func json(_ report: ActionReport) throws -> String {
        let value = ActionReportJSON(report: report, listsWarnings: listsWarnings)
        return try Self.encode(value)
    }

    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
    }

    private func statusLine(_ report: ActionReport) -> String {
        let outcome: String
        switch report.terminationStatus {
        case .exited(0):
            outcome = "SUCCEEDED"
        case .exited:
            outcome = "FAILED"
        case .signaled:
            outcome = "INTERRUPTED"
        }
        var details: [String] = []
        switch report.terminationStatus {
        case .exited(0):
            break
        case .exited(let status):
            details.append("exit \(status)")
        case .signaled(let signal):
            details.append("signal \(signal)")
        }
        details.append(Self.describe(report.duration))
        details.append(report.scheme)
        if let configuration = report.configuration {
            details.append(configuration)
        }
        details.append(report.destination.displayName + (report.destination.wasChosenAutomatically ? ", chosen automatically" : ""))
        return "** \(report.kind.statusName) \(outcome) ** " + details.joined(separator: " · ")
    }

    private func describe(_ issue: ReportedIssue) -> String {
        var text = ""
        if let location = issue.location {
            text += location.displayText(relativeTo: workingDirectory) + ": "
        }
        text += indentContinuationLines(issue.message)
        if let targetName = issue.targetName {
            text += " [\(targetName)]"
        }
        return text
    }

    private func indentContinuationLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\n    ")
    }

    /// `41.2s`, `1m12s`, or `1h02m`.
    static func describe(_ duration: Duration) -> String {
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        if seconds < 60 {
            let tenths = Int((seconds * 10).rounded())
            return "\(tenths / 10).\(tenths % 10)s"
        }
        let wholeSeconds = Int(seconds)
        if wholeSeconds < 3600 {
            return "\(wholeSeconds / 60)m" + twoDigits(wholeSeconds % 60) + "s"
        }
        return "\(wholeSeconds / 3600)h" + twoDigits(wholeSeconds % 3600 / 60) + "m"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

/// The JSON form of a report. Its fields are part of the command's contract;
/// changing them means raising ``ActionReportRenderer/schemaVersion``.
struct ActionReportJSON: Encodable {
    struct Destination: Encodable {
        var specifier: String
        var name: String
        var chosenAutomatically: Bool
    }

    struct Issue: Encodable {
        var message: String
        var file: String?
        var line: Int?
        var column: Int?
        var target: String?
    }

    struct Failure: Encodable {
        var test: String
        var message: String
        var file: String?
        var line: Int?

        private enum CodingKeys: String, CodingKey {
            case test, message, file, line
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(test, forKey: .test)
            try container.encode(message, forKey: .message)
            try container.encode(file, forKey: .file)
            try container.encode(line, forKey: .line)
        }
    }

    struct Excerpt: Encodable {
        /// `errorLines` or `lastLines`.
        var kind: String
        var lines: [String]
    }

    struct Tests: Encodable {
        var total: Int
        var passed: Int
        var failed: Int
        var skipped: Int
        var expectedFailures: Int
        var failures: [Failure]
    }

    var schemaVersion = ActionReportRenderer.schemaVersion
    var action: String
    var succeeded: Bool
    var exitStatus: Int32
    var durationSeconds: Double
    var scheme: String
    var configuration: String?
    var destination: Destination
    var errors: [Issue]
    var warningCount: Int
    var warnings: [Issue]
    var tests: Tests?
    var resultBundlePath: String?
    var logPath: String
    var logExcerpt: Excerpt?
    var notices: [String]

    init(report: ActionReport, listsWarnings: Bool) {
        func issue(_ reported: ReportedIssue) -> Issue {
            Issue(
                message: reported.message,
                file: reported.location?.path.string,
                line: reported.location?.line,
                column: reported.location?.column,
                target: reported.targetName
            )
        }
        let components = report.duration.components
        action = report.kind.buildAction.rawValue
        succeeded = report.succeeded
        exitStatus = report.exitStatus
        durationSeconds = ((Double(components.seconds) + Double(components.attoseconds) / 1e18) * 10).rounded() / 10
        scheme = report.scheme
        configuration = report.configuration
        destination = Destination(
            specifier: report.destination.specifier.rawValue,
            name: report.destination.displayName,
            chosenAutomatically: report.destination.wasChosenAutomatically
        )
        errors = report.errors.map(issue)
        warningCount = report.warningCount
        warnings = listsWarnings ? report.warnings.map(issue) : []
        tests = report.tests.map { counts in
            Tests(
                total: counts.total,
                passed: counts.passed,
                failed: counts.failed,
                skipped: counts.skipped,
                expectedFailures: counts.expectedFailures,
                failures: report.testFailures.map {
                    Failure(test: $0.identifier, message: $0.failureText, file: $0.location?.path.string, line: $0.location?.line)
                }
            )
        }
        resultBundlePath = report.resultBundlePath?.string
        logPath = report.logPath.string
        logExcerpt = report.logExcerpt.map { excerpt in
            switch excerpt {
            case .errorLines(let lines):
                Excerpt(kind: "errorLines", lines: lines)
            case .lastLines(let lines):
                Excerpt(kind: "lastLines", lines: lines)
            }
        }
        notices = report.notices
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, action, succeeded, exitStatus, durationSeconds, scheme, configuration, destination
        case errors, warningCount, warnings, tests, resultBundlePath, logPath, logExcerpt, notices
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(action, forKey: .action)
        try container.encode(succeeded, forKey: .succeeded)
        try container.encode(exitStatus, forKey: .exitStatus)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(scheme, forKey: .scheme)
        // Optional values are written as null rather than left out, so every key is always there.
        try container.encode(configuration, forKey: .configuration)
        try container.encode(destination, forKey: .destination)
        try container.encode(errors, forKey: .errors)
        try container.encode(warningCount, forKey: .warningCount)
        try container.encode(warnings, forKey: .warnings)
        try container.encode(tests, forKey: .tests)
        try container.encode(resultBundlePath, forKey: .resultBundlePath)
        try container.encode(logPath, forKey: .logPath)
        try container.encode(logExcerpt, forKey: .logExcerpt)
        try container.encode(notices, forKey: .notices)
    }
}
