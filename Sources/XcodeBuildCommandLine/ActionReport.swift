package import Foundation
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

    /// Where the build spent its time; only when asked for (`--timing`).
    package var timing: BuildTiming?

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
        notices: [String] = [],
        timing: BuildTiming? = nil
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
        self.timing = timing
    }

    /// The name of the run, from its log: `test-20261130T021500Z`.
    package var runName: String {
        logPath.stem ?? logPath.string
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
        if let timing = report.timing {
            lines += Self.timingLines(timing)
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

    /// The timing section of a text report.
    package static func timingLines(_ timing: BuildTiming) -> [String] {
        var lines = [
            "timing: \(describe(seconds: timing.buildSeconds)) building, \(describe(seconds: timing.taskSeconds)) in \(timing.taskCount) tasks, "
                + "\(oneDecimal(timing.parallelism))× at once",
        ]
        if let criticalPath = timing.criticalPath {
            lines += criticalPathLines(criticalPath)
        }
        if !timing.slowestTargets.isEmpty {
            lines.append("slowest targets:")
            lines += timing.slowestTargets.map {
                "  \($0.name): \(describe(seconds: $0.taskSeconds)) in \($0.taskCount) \($0.taskCount == 1 ? "task" : "tasks"), spanning \(describe(seconds: $0.spanSeconds))"
            }
        }
        if !timing.slowestTasks.isEmpty {
            lines.append("slowest tasks:")
            lines += timing.slowestTasks.map { task in
                "  \(describe(seconds: task.seconds)) \(task.title)" + (task.targetName.map { " [\($0)]" } ?? "")
            }
        }
        return lines
    }

    /// The critical path lines of the timing section: the steps that held the
    /// build up longest, each with what it added, when it finished, and how
    /// many targets wait on it.
    static func criticalPathLines(_ criticalPath: BuildTiming.CriticalPath) -> [String] {
        var firstLine = "critical path: \(count(criticalPath.targetCount, "target", "targets")), done \(describe(seconds: criticalPath.endSeconds)) into the build"
        // Planning is a task of its own in some builds; then the first task starts with the build.
        if criticalPath.startSeconds >= BuildTiming.listedMinimumSeconds {
            firstLine += "; the first task started at \(describe(seconds: criticalPath.startSeconds))"
        }
        var lines = [firstLine]
        let delays = criticalPath.steps.map { "+" + describe(seconds: $0.delaySeconds) }
        let delayWidth = delays.map(\.count).max() ?? 0
        for (step, delay) in zip(criticalPath.steps, delays) {
            var line = "  " + delay + String(repeating: " ", count: delayWidth - delay.count)
                + "  \(step.target), done at \(describe(seconds: step.endSeconds))"
            if step.dependentCount > 0 {
                line += ", \(count(step.dependentCount, "target waits", "targets wait")) on it"
            }
            lines.append(line)
        }
        if criticalPath.omittedStepCount > 0 {
            lines.append("  \(count(criticalPath.omittedStepCount, "more step", "more steps")), \(describe(seconds: criticalPath.omittedSeconds)) together")
        }
        return lines
    }

    /// `1 target`, `2 targets`.
    private static func count(_ number: Int, _ singular: String, _ plural: String) -> String {
        "\(number) \(number == 1 ? singular : plural)"
    }

    static func describe(seconds: Double) -> String {
        describe(.milliseconds(Int((seconds * 1000).rounded())))
    }

    /// One decimal place, without `String(format:)`.
    static func oneDecimal(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        return "\(tenths / 10).\(abs(tenths % 10))"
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
            return oneDecimal(seconds) + "s"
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

/// The JSON form of a report, which is also how a run saves its report.
/// Its fields are part of the command's contract; changing them means
/// raising ``ActionReportRenderer/schemaVersion``.
struct ActionReportJSON: Codable {
    struct Destination: Codable {
        var specifier: String
        var name: String
        var chosenAutomatically: Bool
    }

    struct Issue: Codable {
        var message: String
        var file: String?
        var line: Int?
        var column: Int?
        var target: String?

        init(_ issue: ReportedIssue) {
            message = issue.message
            file = issue.location?.path.string
            line = issue.location?.line
            column = issue.location?.column
            target = issue.targetName
        }

        var reportedIssue: ReportedIssue {
            ReportedIssue(
                message: message,
                location: file.map { SourceLocation(path: FilePath($0), line: line, column: column) },
                targetName: target
            )
        }

        private enum CodingKeys: String, CodingKey {
            case message, file, line, column, target
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(message, forKey: .message)
            try container.encodeIfPresent(file, forKey: .file)
            try container.encodeIfPresent(line, forKey: .line)
            try container.encodeIfPresent(column, forKey: .column)
            try container.encodeIfPresent(target, forKey: .target)
        }
    }

    struct Failure: Codable {
        var test: String
        var message: String
        var file: String?
        var line: Int?

        private enum CodingKeys: String, CodingKey {
            case test, message, file, line
        }

        init(_ failure: TestFailure) {
            test = failure.identifier
            message = failure.failureText
            file = failure.location?.path.string
            line = failure.location?.line
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            test = try container.decode(String.self, forKey: .test)
            message = try container.decode(String.self, forKey: .message)
            file = try container.decodeIfPresent(String.self, forKey: .file)
            line = try container.decodeIfPresent(Int.self, forKey: .line)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(test, forKey: .test)
            try container.encode(message, forKey: .message)
            try container.encode(file, forKey: .file)
            try container.encode(line, forKey: .line)
        }

        var testFailure: TestFailure {
            TestFailure(testName: test, failureText: message, location: file.map { SourceLocation(path: FilePath($0), line: line) })
        }
    }

    struct Tests: Codable {
        var total: Int
        var passed: Int
        var failed: Int
        var skipped: Int
        var expectedFailures: Int
        var failures: [Failure]
    }

    struct Excerpt: Codable {
        /// `errorLines` or `lastLines`.
        var kind: String
        var lines: [String]
    }

    struct Timing: Codable {
        struct Target: Codable {
            var name: String
            var taskSeconds: Double
            var taskCount: Int
            var spanSeconds: Double
        }

        struct Task: Codable {
            var title: String
            var target: String?
            var seconds: Double

            private enum CodingKeys: String, CodingKey {
                case title, target, seconds
            }

            init(title: String, target: String?, seconds: Double) {
                self.title = title
                self.target = target
                self.seconds = seconds
            }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                title = try container.decode(String.self, forKey: .title)
                target = try container.decodeIfPresent(String.self, forKey: .target)
                seconds = try container.decode(Double.self, forKey: .seconds)
            }

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(title, forKey: .title)
                try container.encode(target, forKey: .target)
                try container.encode(seconds, forKey: .seconds)
            }
        }

        struct CriticalPath: Codable {
            struct Step: Codable {
                var target: String
                var project: String
                var delaySeconds: Double
                var endSeconds: Double
                var dependentCount: Int
            }

            var targetCount: Int
            var startSeconds: Double
            var endSeconds: Double
            var steps: [Step]
            var omittedStepCount: Int
            var omittedSeconds: Double

            init(_ criticalPath: BuildTiming.CriticalPath) {
                targetCount = criticalPath.targetCount
                startSeconds = Timing.rounded(criticalPath.startSeconds)
                endSeconds = Timing.rounded(criticalPath.endSeconds)
                steps = criticalPath.steps.map {
                    Step(
                        target: $0.target.name,
                        project: $0.target.projectName,
                        delaySeconds: Timing.rounded($0.delaySeconds),
                        endSeconds: Timing.rounded($0.endSeconds),
                        dependentCount: $0.dependentCount
                    )
                }
                omittedStepCount = criticalPath.omittedStepCount
                omittedSeconds = Timing.rounded(criticalPath.omittedSeconds)
            }

            var buildCriticalPath: BuildTiming.CriticalPath {
                BuildTiming.CriticalPath(
                    targetCount: targetCount,
                    startSeconds: startSeconds,
                    endSeconds: endSeconds,
                    steps: steps.map {
                        BuildTiming.CriticalPathStep(
                            target: TargetIdentity(name: $0.target, projectName: $0.project),
                            delaySeconds: $0.delaySeconds,
                            endSeconds: $0.endSeconds,
                            dependentCount: $0.dependentCount
                        )
                    },
                    omittedStepCount: omittedStepCount,
                    omittedSeconds: omittedSeconds
                )
            }
        }

        var buildSeconds: Double
        var taskSeconds: Double
        var taskCount: Int
        var parallelism: Double
        var slowestTargets: [Target]
        var slowestTasks: [Task]
        /// `null` without a target graph; missing from reports saved before there was one.
        var criticalPath: CriticalPath?

        private enum CodingKeys: String, CodingKey {
            case buildSeconds, taskSeconds, taskCount, parallelism, slowestTargets, slowestTasks, criticalPath
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            buildSeconds = try container.decode(Double.self, forKey: .buildSeconds)
            taskSeconds = try container.decode(Double.self, forKey: .taskSeconds)
            taskCount = try container.decode(Int.self, forKey: .taskCount)
            parallelism = try container.decode(Double.self, forKey: .parallelism)
            slowestTargets = try container.decode([Target].self, forKey: .slowestTargets)
            slowestTasks = try container.decode([Task].self, forKey: .slowestTasks)
            criticalPath = try container.decodeIfPresent(CriticalPath.self, forKey: .criticalPath)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(buildSeconds, forKey: .buildSeconds)
            try container.encode(taskSeconds, forKey: .taskSeconds)
            try container.encode(taskCount, forKey: .taskCount)
            try container.encode(parallelism, forKey: .parallelism)
            try container.encode(slowestTargets, forKey: .slowestTargets)
            try container.encode(slowestTasks, forKey: .slowestTasks)
            try container.encode(criticalPath, forKey: .criticalPath)
        }

        init(_ timing: BuildTiming) {
            buildSeconds = Self.rounded(timing.buildSeconds)
            taskSeconds = Self.rounded(timing.taskSeconds)
            taskCount = timing.taskCount
            parallelism = Self.rounded(timing.parallelism)
            slowestTargets = timing.slowestTargets.map {
                Target(name: $0.name, taskSeconds: Self.rounded($0.taskSeconds), taskCount: $0.taskCount, spanSeconds: Self.rounded($0.spanSeconds))
            }
            slowestTasks = timing.slowestTasks.map { Task(title: $0.title, target: $0.targetName, seconds: Self.rounded($0.seconds)) }
            criticalPath = timing.criticalPath.map(CriticalPath.init)
        }

        var buildTiming: BuildTiming {
            BuildTiming(
                buildSeconds: buildSeconds,
                taskSeconds: taskSeconds,
                taskCount: taskCount,
                slowestTargets: slowestTargets.map {
                    BuildTiming.Target(name: $0.name, taskSeconds: $0.taskSeconds, taskCount: $0.taskCount, spanSeconds: $0.spanSeconds)
                },
                slowestTasks: slowestTasks.map { BuildTiming.Task(title: $0.title, targetName: $0.target, seconds: $0.seconds) },
                criticalPath: criticalPath?.buildCriticalPath
            )
        }

        /// Hundredths of a second are enough to compare and keep the JSON short.
        static func rounded(_ value: Double) -> Double {
            (value * 100).rounded() / 100
        }
    }

    var schemaVersion = ActionReportRenderer.schemaVersion
    var action: String
    var succeeded: Bool
    var exitStatus: Int32
    /// The signal that ended xcodebuild, or `nil` when it exited.
    var signal: Int32?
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
    var timing: Timing?

    init(report: ActionReport, listsWarnings: Bool) {
        let components = report.duration.components
        action = report.kind.buildAction.rawValue
        succeeded = report.succeeded
        exitStatus = report.exitStatus
        if case .signaled(let signal) = report.terminationStatus {
            self.signal = signal
        }
        durationSeconds = ((Double(components.seconds) + Double(components.attoseconds) / 1e18) * 10).rounded() / 10
        scheme = report.scheme
        configuration = report.configuration
        destination = Destination(
            specifier: report.destination.specifier.rawValue,
            name: report.destination.displayName,
            chosenAutomatically: report.destination.wasChosenAutomatically
        )
        errors = report.errors.map(Issue.init)
        warningCount = report.warningCount
        warnings = listsWarnings ? report.warnings.map(Issue.init) : []
        tests = report.tests.map { counts in
            Tests(
                total: counts.total,
                passed: counts.passed,
                failed: counts.failed,
                skipped: counts.skipped,
                expectedFailures: counts.expectedFailures,
                failures: report.testFailures.map(Failure.init)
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
        timing = report.timing.map(Timing.init)
    }

    /// The report this JSON describes, as a saved run reads back.
    var actionReport: ActionReport {
        let kind: ActionKind = switch action {
        case "build-for-testing": .build(forTesting: true)
        case "test": .test(withoutBuilding: false)
        case "test-without-building": .test(withoutBuilding: true)
        default: .build(forTesting: false)
        }
        return ActionReport(
            kind: kind,
            scheme: scheme,
            configuration: configuration,
            destination: ResolvedDestination(
                specifier: DestinationSpecifier(rawValue: destination.specifier),
                displayName: destination.name,
                wasChosenAutomatically: destination.chosenAutomatically
            ),
            terminationStatus: signal.map { .signaled($0) } ?? .exited(exitStatus),
            duration: .milliseconds(Int((durationSeconds * 1000).rounded())),
            errors: errors.map(\.reportedIssue),
            warnings: warnings.map(\.reportedIssue),
            warningCount: warningCount,
            tests: tests.map { TestCounts(total: $0.total, passed: $0.passed, failed: $0.failed, skipped: $0.skipped, expectedFailures: $0.expectedFailures) },
            testFailures: tests?.failures.map(\.testFailure) ?? [],
            resultBundlePath: resultBundlePath.map { FilePath($0) },
            logPath: FilePath(logPath),
            logExcerpt: logExcerpt.map { $0.kind == "errorLines" ? .errorLines($0.lines) : .lastLines($0.lines) },
            notices: notices,
            timing: timing?.buildTiming
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, action, succeeded, exitStatus, signal, durationSeconds, scheme, configuration, destination
        case errors, warningCount, warnings, tests, resultBundlePath, logPath, logExcerpt, notices, timing
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        action = try container.decode(String.self, forKey: .action)
        succeeded = try container.decode(Bool.self, forKey: .succeeded)
        exitStatus = try container.decode(Int32.self, forKey: .exitStatus)
        signal = try container.decodeIfPresent(Int32.self, forKey: .signal)
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        scheme = try container.decode(String.self, forKey: .scheme)
        configuration = try container.decodeIfPresent(String.self, forKey: .configuration)
        destination = try container.decode(Destination.self, forKey: .destination)
        errors = try container.decode([Issue].self, forKey: .errors)
        warningCount = try container.decode(Int.self, forKey: .warningCount)
        warnings = try container.decode([Issue].self, forKey: .warnings)
        tests = try container.decodeIfPresent(Tests.self, forKey: .tests)
        resultBundlePath = try container.decodeIfPresent(String.self, forKey: .resultBundlePath)
        logPath = try container.decode(String.self, forKey: .logPath)
        logExcerpt = try container.decodeIfPresent(Excerpt.self, forKey: .logExcerpt)
        notices = try container.decode([String].self, forKey: .notices)
        timing = try container.decodeIfPresent(Timing.self, forKey: .timing)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(action, forKey: .action)
        try container.encode(succeeded, forKey: .succeeded)
        try container.encode(exitStatus, forKey: .exitStatus)
        // Optional values are written as null rather than left out, so every key is always there.
        try container.encode(signal, forKey: .signal)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(scheme, forKey: .scheme)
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
        try container.encode(timing, forKey: .timing)
    }
}

extension ActionReport {
    /// The report a run saved as JSON.
    package init(savedJSON data: Data) throws {
        self = try JSONDecoder().decode(ActionReportJSON.self, from: data).actionReport
    }

    /// The report as a run saves it: JSON with every warning.
    package func savedJSON() throws -> Data {
        Data(try ActionReportRenderer.encode(ActionReportJSON(report: self, listsWarnings: true)).utf8)
    }
}
