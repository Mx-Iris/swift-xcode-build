package import Foundation
package import System
package import XcodeBuild

/// How an xcodebuild run ended.
package struct ActionOutcome: Sendable, Hashable {
    package var terminationStatus: XcodeBuildTerminationStatus
    package var duration: Duration

    /// The last lines of the log that aren't blank.
    package var logTail: [String]

    /// The first lines of the log that contain `error:`.
    package var errorLines: [String]

    package init(terminationStatus: XcodeBuildTerminationStatus, duration: Duration, logTail: [String], errorLines: [String] = []) {
        self.terminationStatus = terminationStatus
        self.duration = duration
        self.logTail = logTail
        self.errorLines = errorLines
    }

    /// The error lines when there are any, otherwise the last lines; `nil` when the log was empty.
    package var excerpt: LogExcerpt? {
        if !errorLines.isEmpty {
            return .errorLines(errorLines)
        }
        return logTail.isEmpty ? nil : .lastLines(logTail)
    }
}

/// Runs one build or test from start to report: chooses the destination,
/// runs xcodebuild with a fresh result bundle, keeps its log, and reads the
/// result bundle back.
package struct ActionRunner: Sendable {
    /// How many lines of the log a report can show.
    package static let logTailLineCount = 30

    /// How many lines with `error:` a report can show.
    package static let errorLineCount = 20

    package var tool: XcodeBuildTool
    package var resultBundleReader: ResultBundleReader

    /// Where runs without a derived data path keep their result bundles and logs.
    package var temporaryDirectory: FilePath

    /// Where to copy the log while xcodebuild writes it, such as standard
    /// error for `--verbose`; `nil` to only write it to the log file.
    package var logEchoDestination: FileDescriptor?

    /// Where to announce a run once its destination and log are known, such
    /// as standard error; `nil` for no announcement.
    package var statusDestination: FileDescriptor?

    /// Whether to read where the build spent its time (`--timing`).
    package var readsTiming: Bool

    /// The time a run's files are named after.
    package var currentDate: @Sendable () -> Date

    package init(
        tool: XcodeBuildTool,
        resultBundleReader: ResultBundleReader = ResultBundleReader(),
        temporaryDirectory: FilePath,
        logEchoDestination: FileDescriptor? = nil,
        statusDestination: FileDescriptor? = nil,
        readsTiming: Bool = false,
        currentDate: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.tool = tool
        self.resultBundleReader = resultBundleReader
        self.temporaryDirectory = temporaryDirectory
        self.logEchoDestination = logEchoDestination
        self.statusDestination = statusDestination
        self.readsTiming = readsTiming
        self.currentDate = currentDate
    }

    /// Runs the request and reports what happened.
    ///
    /// A failing build or test is not an error: it's a report whose
    /// ``ActionReport/succeeded`` is false. Errors are for the runs that
    /// could not happen, such as an xcodebuild that would not start.
    package func perform(_ request: ActionRequest) async throws -> ActionReport {
        let destination = try await DestinationResolver(tool: tool).resolve(
            request.destination,
            isTesting: request.kind.isTesting,
            container: request.container,
            scheme: request.scheme,
            derivedDataPath: request.derivedDataPath
        )
        let location = RunArtifactsLocation(derivedDataPath: request.derivedDataPath, temporaryDirectory: temporaryDirectory)
        let artifacts = try location.allocate(action: request.kind.buildAction.rawValue, at: currentDate())
        let command = request.makeBuildCommand(destination: destination.specifier, resultBundlePath: artifacts.resultBundlePath)
        announce(request, destination: destination, logPath: artifacts.logPath)
        let outcome = try await run(command, logPath: artifacts.logPath)
        var report = ActionReport(
            kind: request.kind,
            scheme: request.scheme,
            configuration: request.configuration,
            destination: destination,
            terminationStatus: outcome.terminationStatus,
            duration: outcome.duration,
            logPath: artifacts.logPath
        )
        await readResultBundle(at: artifacts.resultBundlePath, isTesting: request.kind.isTesting, into: &report)
        // Without diagnostics to explain a failure, the end of the log is the best explanation there is.
        if !report.succeeded && report.errors.isEmpty && report.testFailures.isEmpty {
            report.logExcerpt = outcome.excerpt
        }
        if readsTiming {
            await resultBundleReader.addTiming(to: &report)
        }
        do {
            try report.savedJSON().write(to: URL(filePath: artifacts.reportPath.string))
        } catch {
            report.notices.append("the report could not be saved: \(error)")
        }
        return report
    }

    /// `swift-xcode-build: test App on iPhone 17 (iOS 27.0), chosen automatically; log: …`,
    /// so that whoever waits knows which log to follow.
    private func announce(_ request: ActionRequest, destination: ResolvedDestination, logPath: FilePath) {
        guard let statusDestination else {
            return
        }
        var line = "swift-xcode-build: \(request.kind.buildAction.rawValue) \(request.scheme) on \(destination.displayName)"
        if destination.wasChosenAutomatically {
            line += ", chosen automatically"
        }
        line += "; log: \(logPath.string)\n"
        _ = try? statusDestination.writeAll(Array(line.utf8))
    }

    /// Runs xcodebuild, writing its log to a file, and returns how it ended.
    /// A failing xcodebuild is an outcome, not an error.
    package func run(_ command: BuildCommand, logPath: FilePath) async throws -> ActionOutcome {
        let logFile = try FileDescriptor.open(
            logPath,
            .writeOnly,
            options: [.create, .truncate],
            permissions: [.ownerReadWrite, .groupRead, .otherRead]
        )
        defer {
            try? logFile.close()
        }
        let logEchoDestination = self.logEchoDestination
        let start = ContinuousClock.now
        var logTail: [String] = []
        var errorLines: [String] = []
        let terminationStatus: XcodeBuildTerminationStatus
        do {
            _ = try await tool.run(command) { output in
                for try await line in output {
                    let bytes = Array((line.text + "\n").utf8)
                    try logFile.writeAll(bytes)
                    try logEchoDestination?.writeAll(bytes)
                    if line.text.contains("error:") && errorLines.count < Self.errorLineCount {
                        errorLines.append(line.text.trimmingCharacters(in: .whitespaces))
                    }
                    // Blank lines say nothing in a report; the log file keeps them.
                    if line.text.contains(where: { !$0.isWhitespace }) {
                        logTail.append(line.text)
                    }
                    if logTail.count > Self.logTailLineCount {
                        logTail.removeFirst()
                    }
                }
            }
            terminationStatus = .exited(0)
        } catch {
            // Not `catch where`: with a typed throw, Swift 6.2 (Xcode 26.6) crashes compiling it.
            guard error.code == .commandFailed else {
                throw error
            }
            terminationStatus = error.terminationStatus ?? .exited(1)
        }
        return ActionOutcome(terminationStatus: terminationStatus, duration: ContinuousClock.now - start, logTail: logTail, errorLines: errorLines)
    }

    private func readResultBundle(at path: FilePath, isTesting: Bool, into report: inout ActionReport) async {
        guard FileManager.default.fileExists(atPath: path.string) else {
            report.notices.append("xcodebuild wrote no result bundle")
            return
        }
        report.resultBundlePath = path
        do {
            let results = try await resultBundleReader.buildResults(at: path)
            report.errors = ReportedIssue.withoutNoise(results.errors.map(ReportedIssue.init))
            report.warnings = ReportedIssue.withoutNoise(results.warnings.map(ReportedIssue.init) + results.analyzerWarnings.map(ReportedIssue.init))
            report.warningCount = report.warnings.count
        } catch {
            report.notices.append("the build results could not be read: \(error)")
        }
        guard isTesting else {
            return
        }
        do {
            let summary = try await resultBundleReader.testSummary(at: path)
            // A test run that failed to build still has a summary, with every count zero;
            // reporting "0 passed, 0 failed" would read as if the tests had run.
            if summary.totalTestCount == 0 && !report.errors.isEmpty {
                return
            }
            report.tests = TestCounts(
                total: summary.totalTestCount,
                passed: summary.passedTests,
                failed: summary.failedTests,
                skipped: summary.skippedTests,
                expectedFailures: summary.expectedFailures
            )
            report.testFailures = summary.testFailures
            // Where each failure is comes from the test tree; without it the failures still stand.
            if !summary.testFailures.isEmpty, let tree = try? await resultBundleReader.testTree(at: path) {
                report.testFailures = tree.locating(summary.testFailures)
            }
        } catch {
            // A test run that failed to build has no test results; its build errors say why.
            if report.errors.isEmpty {
                report.notices.append("the test results could not be read: \(error)")
            }
        }
    }
}
