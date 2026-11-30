import Foundation
import System
import Testing
import TestingSupport
import XcodeBuild
import XcodeBuildCommandLine

/// Runs against a fake xcodebuild that writes a log and an empty result
/// bundle, and a fake xcrun that answers with recorded xcresulttool output.
@Suite(.timeLimit(.minutes(1)))
struct `Running a build or a test` {
    @Test func `a failing build reports xcodebuild's exit status and the errors in the result bundle`() async throws {
        let run = try FakeRun(exitStatus: 65, buildResults: .recorded("build-results-compile-error.json"))
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(!report.succeeded)
        #expect(report.exitStatus == 65)
        #expect(report.errors == [ReportedIssue(
            message: "Cannot find 'undefinedName' in scope",
            location: SourceLocation(path: "/Users/tester/MinimalPackage/Sources/MinimalLibrary/Broken.swift", line: 3, column: 5)
        )])
        #expect(report.logExcerpt == nil)
    }

    @Test func `a run that succeeds reports success and no log`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: .recorded("build-results-test-action.json"))
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.succeeded)
        #expect(report.exitStatus == 0)
        #expect(report.errors.isEmpty)
        #expect(report.logExcerpt == nil)
        #expect(report.notices.isEmpty)
    }

    @Test func `xcodebuild gets a fresh result bundle under the derived data path`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: .recorded("build-results-test-action.json"))
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        let resultBundlePath = try #require(report.resultBundlePath)
        #expect(resultBundlePath.removingLastComponent() == run.derivedData.path.appending("Logs/swift-xcode-build"))
        #expect(resultBundlePath.lastComponent?.string == "build-20261130T021500Z.xcresult")
        let arguments = try run.xcodebuildArguments()
        #expect(arguments == [
            "-scheme", "App",
            "-destination", "platform=macOS",
            "-derivedDataPath", run.derivedData.path.string,
            "-resultBundlePath", resultBundlePath.string,
            "-skipPackagePluginValidation",
            "-skipMacroValidation",
            "build",
        ])
    }

    @Test func `the run announces its destination and its log before xcodebuild starts`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: .recorded("build-results-test-action.json"))
        defer { run.remove() }
        let statusPath = run.derivedData.path.appending("status.txt")
        let status = try FileDescriptor.open(statusPath, .writeOnly, options: [.create, .truncate], permissions: .ownerReadWrite)

        let report = try await run.perform(.build(forTesting: false), statusDestination: status)
        try status.close()

        #expect(try String(contentsOfFile: statusPath.string, encoding: .utf8) == "swift-xcode-build: build App on macOS; log: \(report.logPath.string)\n")
    }

    @Test func `the whole log goes to the log file, and to the echo destination when there is one`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: .recorded("build-results-test-action.json"))
        defer { run.remove() }
        let echoPath = run.derivedData.path.appending("echo.txt")
        let echo = try FileDescriptor.open(echoPath, .writeOnly, options: [.create, .truncate], permissions: .ownerReadWrite)

        let report = try await run.perform(.build(forTesting: false), logEchoDestination: echo)
        try echo.close()

        let expectedLog = "first line\n   \nsecond line\n"
        #expect(try String(contentsOfFile: report.logPath.string, encoding: .utf8) == expectedLog)
        #expect(try String(contentsOfFile: echoPath.string, encoding: .utf8) == expectedLog)
    }

    @Test func `a test run reports its test counts and failed tests`() async throws {
        let run = try FakeRun(
            exitStatus: 65,
            buildResults: .recorded("build-results-test-action.json"),
            testSummary: .recorded("test-results-summary-failures.json")
        )
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.tests == TestCounts(total: 3, passed: 1, failed: 2, skipped: 0, expectedFailures: 0))
        #expect(report.testFailures.map(\.identifier) == ["MinimalLibraryTests/failsOnPurpose()", "MinimalLibraryTests/LegacyTests/testFailsToo()"])
        #expect(report.exitStatus == 65)
        #expect(report.notices.isEmpty)
    }

    @Test(arguments: [
        ("Xcode-27.2", "/Users/tester/MinimalPackage/Tests/MinimalLibraryTests/FailingTests.swift"),
        // Xcode 26 writes only the file name, in front of the failure message.
        ("Xcode-26.6", "FailingTests.swift"),
    ])
    func `failed tests carry the file and line of their failure`(xcodeVersion: String, path: String) async throws {
        let run = try FakeRun(
            exitStatus: 65,
            xcodeVersion: xcodeVersion,
            buildResults: .recorded("build-results-test-action.json"),
            testSummary: .recorded("test-results-summary-failures.json"),
            testTree: .recorded("test-results-tests-failures.json")
        )
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.testFailures.map(\.location) == [
            SourceLocation(path: FilePath(path), line: 6),
            SourceLocation(path: FilePath(path), line: 11),
        ])
    }

    @Test func `failed tests are still reported when the test tree can't be read`() async throws {
        let run = try FakeRun(
            exitStatus: 65,
            buildResults: .recorded("build-results-test-action.json"),
            testSummary: .recorded("test-results-summary-failures.json"),
            testTree: .failing
        )
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.testFailures.count == 2)
        #expect(report.testFailures.allSatisfy { $0.location == nil })
        #expect(report.notices.isEmpty)
    }

    @Test func `a test run that fails to build reports the build errors and no test results`() async throws {
        let run = try FakeRun(exitStatus: 65, buildResults: .recorded("build-results-compile-error.json"), testSummary: .failing)
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.errors.count == 1)
        #expect(report.tests == nil)
        #expect(report.notices.isEmpty)
    }

    @Test func `a test run that failed to build has no test counts and no note that testing was cancelled`() async throws {
        let run = try FakeRun(
            exitStatus: 65,
            buildResults: .recorded("build-results-test-action-build-failed.json"),
            testSummary: .recorded("test-results-summary-build-failed.json")
        )
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.tests == nil)
        #expect(report.errors.map(\.message) == ["Cannot find 'undefinedName' in scope"])
        #expect(!ActionReportRenderer().text(report).contains("tests:"))
    }

    @Test func `a warning reported both in a macro expansion and where the macro is used is reported once, where it's used`() async throws {
        let macroBuffer = "file:///var/folders/T/swift-generated-sources/@__swiftmacro_5Tests0B6swift_expectfMf_.swift#StartingColumnNumber=47&StartingLineNumber=0"
        let callSite = "file:///Work/Tests/DynamicObjectTests.swift#StartingColumnNumber=36&StartingLineNumber=276"
        let unused = "file:///Work/Tests/DynamicObjectTests.swift#StartingColumnNumber=8&StartingLineNumber=396"
        let run = try FakeRun(exitStatus: 0, buildResults: .inline("""
            {"status": "succeeded", "errorCount": 0, "errors": [], "analyzerWarnings": [], "warningCount": 4, "warnings": [
              {"issueType": "Swift Compiler Warning", "message": "Instance method 'wait' is unavailable from asynchronous contexts", "sourceURL": "\(macroBuffer)"},
              {"issueType": "Swift Compiler Warning", "message": "Instance method 'wait' is unavailable from asynchronous contexts", "sourceURL": "\(callSite)"},
              {"issueType": "Swift Compiler Warning", "message": "Result of call to 'withUnsafePointer(to:_:)' is unused", "sourceURL": "\(unused)"},
              {"issueType": "Swift Compiler Warning", "message": "Result of call to 'withUnsafePointer(to:_:)' is unused", "sourceURL": "\(unused)"}
            ]}
            """))
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.warnings.map { $0.location?.line } == [277, 397])
        #expect(report.warningCount == 2)
    }

    @Test func `without a result bundle the report shows the end of the log`() async throws {
        let run = try FakeRun(exitStatus: 64, createsResultBundle: false, buildResults: nil)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.resultBundlePath == nil)
        #expect(report.notices == ["xcodebuild wrote no result bundle"])
        #expect(report.logExcerpt == .lastLines(["first line", "second line"]))
        #expect(report.exitStatus == 64)
    }

    @Test func `a log with error lines shows only those`() async throws {
        let run = try FakeRun(
            exitStatus: 65,
            extraScript: #"""
                echo "Resolve Package Graph"
                echo "xcodebuild: error: The workspace named \"App\" does not contain a scheme named \"Nope\"."
                echo "Resolved source packages:"
                """#,
            buildResults: .recorded("build-results-usage-error.json")
        )
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.errors.isEmpty)
        #expect(report.logExcerpt == .errorLines([#"xcodebuild: error: The workspace named "App" does not contain a scheme named "Nope"."#]))
    }

    @Test func `a result bundle that can't be read keeps the exit status and says so`() async throws {
        let run = try FakeRun(exitStatus: 65, buildResults: .failing)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.exitStatus == 65)
        #expect(report.notices.count == 1)
        #expect(report.notices.first?.hasPrefix("the build results could not be read: xcresulttool get build-results failed") == true)
        #expect(report.logExcerpt == .lastLines(["first line", "second line"]))
    }

    @Test func `xcodebuild ended by a signal exits with 128 plus the signal`() async throws {
        let run = try FakeRun(exitStatus: 0, extraScript: "kill -TERM $$", buildResults: .failing)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.terminationStatus == .signaled(SIGTERM))
        #expect(report.exitStatus == 128 + SIGTERM)
    }
}

/// How the fake xcrun answers one `xcresulttool get` request.
enum XcresulttoolAnswer {
    /// A recorded output file.
    case recorded(String)

    /// JSON written in the test.
    case inline(String)

    /// xcresulttool fails.
    case failing
}

/// A fake xcodebuild and a fake xcrun, and a derived data directory, for one test.
struct FakeRun {
    let xcodebuild: FakeXcodeBuild
    let xcrun: FakeXcodeBuild
    let derivedData: TemporaryDirectory

    /// - Parameters:
    ///   - extraScript: Lines the fake xcodebuild runs after writing its log, before it exits.
    ///   - xcodeVersion: The Xcode whose recorded output the answers use.
    init(
        exitStatus: Int32,
        createsResultBundle: Bool = true,
        extraScript: String = "",
        xcodeVersion: String = "Xcode-27.2",
        buildResults: XcresulttoolAnswer?,
        testSummary: XcresulttoolAnswer? = nil,
        testTree: XcresulttoolAnswer? = nil,
        buildLog: XcresulttoolAnswer? = nil
    ) throws {
        xcodebuild = try FakeXcodeBuild("""
            previous=""
            for argument in "$@"; do
              if [ "$previous" = "-resultBundlePath" ]; then bundle="$argument"; fi
              previous="$argument"
            done
            printf '%s\\n' "$@" > "$(dirname "$0")/arguments"
            echo "first line"
            echo "   "
            echo "second line" >&2
            \(createsResultBundle ? #"mkdir -p "$bundle""# : "")
            \(extraScript)
            exit \(exitStatus)
            """)
        let answers = try TemporaryDirectory()
        func answer(_ answer: XcresulttoolAnswer?, name: String) throws -> String {
            switch answer {
            case .recorded(let fileName):
                return "cat '\(Fixtures.outputPath(fileName, recordedWith: xcodeVersion).string)'"
            case .inline(let json):
                let path = answers.path.appending(name + ".json")
                try json.write(toFile: path.string, atomically: true, encoding: .utf8)
                return "cat '\(path.string)'"
            case .failing, nil:
                return "echo 'no such result' >&2; exit 1"
            }
        }
        xcrun = try FakeXcodeBuild("""
            case "$*" in
              *build-results*) \(try answer(buildResults, name: "build-results")) ;;
              *"test-results summary"*) \(try answer(testSummary, name: "test-summary")) ;;
              *"test-results tests"*) \(try answer(testTree, name: "test-tree")) ;;
              *"get log"*) \(try answer(buildLog, name: "build-log")) ;;
            esac
            """, named: "xcrun")
        derivedData = answers
    }

    func perform(
        _ kind: ActionKind,
        logEchoDestination: FileDescriptor? = nil,
        statusDestination: FileDescriptor? = nil,
        readsTiming: Bool = false
    ) async throws -> ActionReport {
        let runner = ActionRunner(
            tool: xcodebuild.tool,
            resultBundleReader: ResultBundleReader(xcrunPath: xcrun.executablePath),
            temporaryDirectory: derivedData.path,
            logEchoDestination: logEchoDestination,
            statusDestination: statusDestination,
            readsTiming: readsTiming,
            currentDate: { Date(timeIntervalSince1970: 1_796_004_900) }
        )
        return try await runner.perform(ActionRequest(kind: kind, scheme: "App", derivedDataPath: derivedData.path))
    }

    /// Where the runs keep their files.
    var location: RunArtifactsLocation {
        RunArtifactsLocation(derivedDataPath: derivedData.path, temporaryDirectory: derivedData.path)
    }

    func xcodebuildArguments() throws -> [String] {
        try String(contentsOfFile: xcodebuild.path("arguments"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func remove() {
        xcodebuild.remove()
        xcrun.remove()
        derivedData.remove()
    }
}
