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
        let run = try FakeRun(exitStatus: 65, buildResults: "build-results-compile-error.json")
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(!report.succeeded)
        #expect(report.exitStatus == 65)
        #expect(report.errors == [ReportedIssue(
            message: "Cannot find 'undefinedName' in scope",
            location: SourceLocation(path: "/Users/tester/MinimalPackage/Sources/MinimalLibrary/Broken.swift", line: 3, column: 5)
        )])
        #expect(report.logTail.isEmpty)
    }

    @Test func `a run that succeeds reports success and no log`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: "build-results-test-action.json")
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.succeeded)
        #expect(report.exitStatus == 0)
        #expect(report.errors.isEmpty)
        #expect(report.logTail.isEmpty)
        #expect(report.notices.isEmpty)
    }

    @Test func `xcodebuild gets a fresh result bundle under the derived data path`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: "build-results-test-action.json")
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

    @Test func `the whole log goes to the log file, and to the echo destination when there is one`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: "build-results-test-action.json")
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
        let run = try FakeRun(exitStatus: 65, buildResults: "build-results-test-action.json", testSummary: "test-results-summary-failures.json")
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.tests == TestCounts(total: 3, passed: 1, failed: 2, skipped: 0, expectedFailures: 0))
        #expect(report.testFailures.map(\.identifier) == ["MinimalLibraryTests/failsOnPurpose()", "MinimalLibraryTests/LegacyTests/testFailsToo()"])
        #expect(report.exitStatus == 65)
        #expect(report.notices.isEmpty)
    }

    @Test func `a test run that fails to build reports the build errors and no test results`() async throws {
        let run = try FakeRun(exitStatus: 65, buildResults: "build-results-compile-error.json", testSummary: nil)
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.errors.count == 1)
        #expect(report.tests == nil)
        #expect(report.notices.isEmpty)
    }

    @Test func `a test run that failed to build has no test counts, though xcresulttool reports zeros`() async throws {
        let run = try FakeRun(
            exitStatus: 65,
            buildResults: "build-results-test-action-build-failed.json",
            testSummary: "test-results-summary-build-failed.json"
        )
        defer { run.remove() }

        let report = try await run.perform(.test(withoutBuilding: false))

        #expect(report.tests == nil)
        #expect(report.errors.map(\.message) == ["Testing cancelled because the build failed.", "Cannot find 'undefinedName' in scope"])
        #expect(!ActionReportRenderer().text(report).contains("tests:"))
    }

    @Test func `without a result bundle the report shows the end of the log`() async throws {
        let run = try FakeRun(exitStatus: 64, createsResultBundle: false, buildResults: nil)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.resultBundlePath == nil)
        #expect(report.notices == ["xcodebuild wrote no result bundle"])
        #expect(report.logTail == ["first line", "second line"])
        #expect(report.exitStatus == 64)
    }

    @Test func `a result bundle with only xcodebuild's placeholder error shows the end of the log`() async throws {
        let run = try FakeRun(exitStatus: 65, buildResults: "build-results-usage-error.json")
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.errors.isEmpty)
        #expect(report.logTail == ["first line", "second line"])
    }

    @Test func `a result bundle that can't be read keeps the exit status and says so`() async throws {
        let run = try FakeRun(exitStatus: 65, buildResults: nil)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.exitStatus == 65)
        #expect(report.notices.count == 1)
        #expect(report.notices.first?.hasPrefix("the build results could not be read: xcresulttool get build-results failed") == true)
        #expect(report.logTail == ["first line", "second line"])
    }

    @Test func `xcodebuild ended by a signal exits with 128 plus the signal`() async throws {
        let run = try FakeRun(exitStatus: 0, extraScript: "kill -TERM $$", buildResults: nil)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false))

        #expect(report.terminationStatus == .signaled(SIGTERM))
        #expect(report.exitStatus == 128 + SIGTERM)
    }
}

/// A fake xcodebuild and a fake xcrun, and a derived data directory, for one test.
struct FakeRun {
    let xcodebuild: FakeXcodeBuild
    let xcrun: FakeXcodeBuild
    let derivedData: TemporaryDirectory

    /// - Parameters:
    ///   - buildResults: The recorded `get build-results` output, or `nil` for an xcrun that fails.
    ///   - testSummary: The recorded `get test-results summary` output, or `nil` for an xcrun that fails.
    init(
        exitStatus: Int32,
        createsResultBundle: Bool = true,
        extraScript: String = "",
        buildResults: String?,
        testSummary: String? = nil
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
        func answer(_ name: String?) -> String {
            guard let name else {
                return "echo 'no such result' >&2; exit 1"
            }
            return "cat '\(Fixtures.outputPath(name, recordedWith: "Xcode-27.2").string)'"
        }
        xcrun = try FakeXcodeBuild("""
            case "$*" in
              *build-results*) \(answer(buildResults)) ;;
              *test-results*) \(answer(testSummary)) ;;
            esac
            """, named: "xcrun")
        derivedData = try TemporaryDirectory()
    }

    func perform(_ kind: ActionKind, logEchoDestination: FileDescriptor? = nil) async throws -> ActionReport {
        let runner = ActionRunner(
            tool: xcodebuild.tool,
            resultBundleReader: ResultBundleReader(xcrunPath: xcrun.executablePath),
            temporaryDirectory: derivedData.path,
            logEchoDestination: logEchoDestination,
            currentDate: { Date(timeIntervalSince1970: 1_796_004_900) }
        )
        return try await runner.perform(ActionRequest(kind: kind, scheme: "App", derivedDataPath: derivedData.path))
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
