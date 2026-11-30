import Foundation
import System
import Testing
import TestingSupport
import XcodeBuild
import XcodeBuildCommandLine

struct `Reading result bundles` {
    @Test(arguments: Fixtures.recordedXcodeVersions)
    func `build results give the errors with their zero-based locations`(xcodeVersion: String) async throws {
        let xcrun = try recordedXcrun("build-results-compile-error.json", recordedWith: xcodeVersion)
        defer { xcrun.remove() }

        let results = try await ResultBundleReader(xcrunPath: xcrun.executablePath).buildResults(at: "/tmp/run.xcresult")

        #expect(results.status == "failed")
        #expect(results.errorCount == 1)
        #expect(results.warningCount == 0)
        let error = try #require(results.errors.first)
        #expect(error.message == "Cannot find 'undefinedName' in scope")
        #expect(error.issueType == "Swift Compiler Error")
        #expect(error.sourceURL?.contains("StartingColumnNumber=4&StartingLineNumber=2") == true)
    }

    @Test(arguments: Fixtures.recordedXcodeVersions)
    func `test summaries give the counts and the failures of swift-testing and XCTest tests`(xcodeVersion: String) async throws {
        let xcrun = try recordedXcrun("test-results-summary-failures.json", recordedWith: xcodeVersion)
        defer { xcrun.remove() }

        let summary = try await ResultBundleReader(xcrunPath: xcrun.executablePath).testSummary(at: "/tmp/run.xcresult")

        #expect(summary.result == "Failed")
        let counts = [summary.totalTestCount, summary.passedTests, summary.failedTests, summary.skippedTests]
        #expect(counts == [3, 1, 2, 0])
        #expect(summary.testFailures.map(\.identifier) == ["MinimalLibraryTests/failsOnPurpose()", "MinimalLibraryTests/LegacyTests/testFailsToo()"])
        #expect(summary.testFailures.last?.failureText == #"XCTAssertEqual failed: ("1") is not equal to ("2")"#)
    }

    @Test func `xcresulttool is asked for the bundle's results in compact JSON`() async throws {
        let recorded = Fixtures.outputPath("build-results-compile-error.json", recordedWith: "Xcode-27.2")
        let xcrun = try FakeXcodeBuild(#"printf '%s\n' "$@" > "$(dirname "$0")/arguments"; cat '\#(recorded.string)'"#, named: "xcrun")
        defer { xcrun.remove() }

        _ = try await ResultBundleReader(xcrunPath: xcrun.executablePath).buildResults(at: "/tmp/run.xcresult")

        let arguments = try String(contentsOfFile: xcrun.path("arguments"), encoding: .utf8)
        #expect(arguments == "xcresulttool\nget\nbuild-results\n--path\n/tmp/run.xcresult\n--compact\n")
    }

    private func recordedXcrun(_ name: String, recordedWith xcodeVersion: String) throws -> FakeXcodeBuild {
        try FakeXcodeBuild("cat '\(Fixtures.outputPath(name, recordedWith: xcodeVersion).string)'", named: "xcrun")
    }
}

struct `Source locations` {
    @Test func `a result bundle's zero-based location becomes the one-based location the compiler prints`() throws {
        let location = try #require(SourceLocation(sourceURL: "file:///Users/tester/MinimalPackage/Sources/MinimalLibrary/Broken.swift#EndingColumnNumber=4&EndingLineNumber=2&StartingColumnNumber=4&StartingLineNumber=2&Timestamp=817698279.990667"))
        #expect(location == SourceLocation(path: "/Users/tester/MinimalPackage/Sources/MinimalLibrary/Broken.swift", line: 3, column: 5))
    }

    @Test func `a location without line numbers is just the file`() throws {
        let location = try #require(SourceLocation(sourceURL: "file:///Users/tester/App/Info.plist"))
        #expect(location.displayText(relativeTo: nil) == "/Users/tester/App/Info.plist")
    }

    @Test func `a source URL that isn't a file URL has no location`() {
        #expect(SourceLocation(sourceURL: "https://example.com/File.swift") == nil)
    }

    @Test(arguments: [
        ("/Users/tester/App", "Sources/View.swift:3:5"),
        ("/Users/tester/App/", "Sources/View.swift:3:5"),
        ("/Users/tester/Other", "/Users/tester/App/Sources/View.swift:3:5"),
        ("/Users/tester/Ap", "/Users/tester/App/Sources/View.swift:3:5"),
    ])
    func `paths inside the working directory are shown relative to it`(workingDirectory: String, text: String) {
        let location = SourceLocation(path: "/Users/tester/App/Sources/View.swift", line: 3, column: 5)
        #expect(location.displayText(relativeTo: FilePath(workingDirectory)) == text)
    }

    @Test func `a path through /private is shortened by a working directory written without it`() throws {
        // The temporary directory is under /var, a symbolic link to /private/var; xcresulttool
        // writes paths under /tmp as /private/tmp.
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let file = directory.path.appending("View.swift")
        try Data().write(to: URL(filePath: file.string))
        let privateFile = FilePath("/private" + file.string)
        try #require(FileManager.default.fileExists(atPath: privateFile.string), "the temporary directory is expected to be under /private")

        #expect(SourceLocation.displayPath(privateFile, relativeTo: directory.path) == "View.swift")
        #expect(SourceLocation.displayPath(file, relativeTo: FilePath("/private" + directory.path.string)) == "View.swift")
    }
}

struct `The report` {
    let failedTestReport = ActionReport(
        kind: .test(withoutBuilding: false),
        scheme: "App",
        configuration: "Debug",
        destination: ResolvedDestination(specifier: DestinationSpecifier("id=UDID"), displayName: "iPhone 17 Pro (iOS 27.2)", wasChosenAutomatically: true),
        terminationStatus: .exited(65),
        duration: .seconds(72),
        errors: [ReportedIssue(message: "Cannot find 'session' in scope", location: SourceLocation(path: "/Work/App/Sources/LoginView.swift", line: 42, column: 17), targetName: "App")],
        warnings: [
            ReportedIssue(message: "Variable 'unused' was never used", location: SourceLocation(path: "/Work/App/Sources/Model.swift", line: 7, column: 9), targetName: "App"),
            ReportedIssue(message: "Unhandled\nsecond line"),
        ],
        warningCount: 2,
        tests: TestCounts(total: 125, passed: 120, failed: 2, skipped: 3, expectedFailures: 0),
        testFailures: [TestFailure(
            testName: "testInvalidPassword()",
            targetName: "AppTests",
            testIdentifierString: "LoginTests/testInvalidPassword()",
            failureText: "XCTAssertEqual failed\nwith detail",
            location: SourceLocation(path: "/Work/App/Tests/LoginTests.swift", line: 44)
        )],
        resultBundlePath: "/DerivedData/Logs/swift-xcode-build/test-20261130T021500Z.xcresult",
        logPath: "/DerivedData/Logs/swift-xcode-build/test-20261130T021500Z.log"
    )

    @Test func `the text of a failed test run`() {
        let text = ActionReportRenderer(workingDirectory: "/Work/App").text(failedTestReport)
        #expect(text == """
            ** TEST FAILED ** exit 65 · 1m12s · App · Debug · iPhone 17 Pro (iOS 27.2), chosen automatically
            error: Sources/LoginView.swift:42:17: Cannot find 'session' in scope [App]
            warnings: 2 (pass --warnings to list them)
            tests: 120 passed, 2 failed, 3 skipped
            failed: AppTests/LoginTests/testInvalidPassword(): Tests/LoginTests.swift:44: XCTAssertEqual failed
                with detail
            result: /DerivedData/Logs/swift-xcode-build/test-20261130T021500Z.xcresult
            log: /DerivedData/Logs/swift-xcode-build/test-20261130T021500Z.log

            """)
    }

    @Test func `--warnings lists every warning instead of counting them`() {
        let text = ActionReportRenderer(listsWarnings: true, workingDirectory: "/Work/App").text(failedTestReport)
        #expect(text.contains("warning: Sources/Model.swift:7:9: Variable 'unused' was never used [App]\nwarning: Unhandled\n    second line\n"))
        #expect(!text.contains("warnings:"))
    }

    @Test func `the text of a successful build is a status line and the two paths`() {
        let report = ActionReport(
            kind: .build(forTesting: false),
            scheme: "App",
            configuration: nil,
            destination: ResolvedDestination(specifier: .macOS(), displayName: "macOS"),
            terminationStatus: .exited(0),
            duration: .milliseconds(4_040),
            resultBundlePath: "/DerivedData/build.xcresult",
            logPath: "/DerivedData/build.log"
        )
        #expect(ActionReportRenderer().text(report) == """
            ** BUILD SUCCEEDED ** 4.0s · App · macOS
            result: /DerivedData/build.xcresult
            log: /DerivedData/build.log

            """)
    }

    @Test func `a run without diagnostics shows its notes and the end of the log`() {
        let report = ActionReport(
            kind: .build(forTesting: true),
            scheme: "App",
            configuration: nil,
            destination: ResolvedDestination(specifier: .macOS(), displayName: "macOS"),
            terminationStatus: .signaled(2),
            duration: .seconds(3_725),
            logPath: "/DerivedData/build.log",
            logExcerpt: .lastLines(["Resolve Package Graph", "** BUILD INTERRUPTED **"]),
            notices: ["xcodebuild wrote no result bundle"]
        )
        #expect(ActionReportRenderer().text(report) == """
            ** TEST BUILD INTERRUPTED ** signal 2 · 1h02m · App · macOS
            note: xcodebuild wrote no result bundle
            last lines of the log:
              Resolve Package Graph
              ** BUILD INTERRUPTED **
            log: /DerivedData/build.log

            """)
    }

    @Test func `the JSON form carries every field with absolute paths`() throws {
        let json = try ActionReportRenderer(workingDirectory: "/Work/App").json(failedTestReport)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])

        #expect(Set(object.keys) == [
            "schemaVersion", "action", "succeeded", "exitStatus", "signal", "durationSeconds", "scheme", "configuration", "destination",
            "errors", "warningCount", "warnings", "tests", "resultBundlePath", "logPath", "logExcerpt", "notices", "timing",
        ])
        #expect(object["schemaVersion"] as? Int == 1)
        #expect(object["action"] as? String == "test")
        #expect(object["succeeded"] as? Bool == false)
        #expect(object["exitStatus"] as? Int == 65)
        #expect(object["durationSeconds"] as? Double == 72)
        #expect((object["warnings"] as? [Any])?.isEmpty == true)
        let error = try #require((object["errors"] as? [[String: Any]])?.first)
        #expect(error["file"] as? String == "/Work/App/Sources/LoginView.swift")
        #expect(error["line"] as? Int == 42)
        #expect(error["column"] as? Int == 17)
        #expect(error["target"] as? String == "App")
        let tests = try #require(object["tests"] as? [String: Any])
        #expect(tests["failed"] as? Int == 2)
        let failure = try #require((tests["failures"] as? [[String: Any]])?.first)
        #expect(failure["test"] as? String == "AppTests/LoginTests/testInvalidPassword()")
        #expect(failure["file"] as? String == "/Work/App/Tests/LoginTests.swift")
        #expect(failure["line"] as? Int == 44)
        #expect(object["logExcerpt"] is NSNull)
        #expect(object["signal"] is NSNull)
        #expect(object["timing"] is NSNull)
    }

    @Test func `the error lines of the log are shown under their own heading, in text and in JSON`() throws {
        let report = ActionReport(
            kind: .build(forTesting: false),
            scheme: "Nope",
            configuration: nil,
            destination: ResolvedDestination(specifier: .macOS(), displayName: "macOS"),
            terminationStatus: .exited(65),
            duration: .seconds(1),
            logPath: "/DerivedData/build.log",
            logExcerpt: .errorLines([#"xcodebuild: error: The workspace named "App" does not contain a scheme named "Nope"."#])
        )

        #expect(ActionReportRenderer().text(report) == #"""
            ** BUILD FAILED ** exit 65 · 1.0s · Nope · macOS
            errors in the log:
              xcodebuild: error: The workspace named "App" does not contain a scheme named "Nope".
            log: /DerivedData/build.log

            """#)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(ActionReportRenderer().json(report).utf8)) as? [String: Any])
        let excerpt = try #require(object["logExcerpt"] as? [String: Any])
        #expect(excerpt["kind"] as? String == "errorLines")
        #expect((excerpt["lines"] as? [String])?.count == 1)
    }

    @Test func `the JSON form of a build writes null for the values it doesn't have`() throws {
        let report = ActionReport(
            kind: .build(forTesting: false),
            scheme: "App",
            configuration: nil,
            destination: ResolvedDestination(specifier: .macOS(), displayName: "macOS"),
            terminationStatus: .exited(0),
            duration: .zero,
            logPath: "/DerivedData/build.log"
        )
        let object = try #require(try JSONSerialization.jsonObject(with: Data(ActionReportRenderer().json(report).utf8)) as? [String: Any])
        #expect(object["tests"] is NSNull)
        #expect(object["configuration"] is NSNull)
        #expect(object["resultBundlePath"] is NSNull)
    }
}

struct `Messages for errors that stop the command` {
    @Test func `a failed xcodebuild query is described by xcodebuild's own error lines`() {
        let error = XcodeBuildError(
            code: .commandFailed,
            commandLine: ["/usr/bin/xcodebuild", "-list", "-json"],
            terminationStatus: .exited(66),
            outputTail: [
                "2026-11-30 11:54:26.604 xcodebuild[14202:1831938] Writing error result bundle to /var/folders/T/ResultBundle.xcresult",
                "xcodebuild: error: The directory /tmp/empty does not contain an Xcode project, workspace or package.",
            ]
        )
        #expect(FailureMessage.text(for: error) == "xcodebuild: error: The directory /tmp/empty does not contain an Xcode project, workspace or package.")
    }

    @Test func `an error without error lines is described in full`() {
        let error = XcodeBuildError(code: .launchFailed, commandLine: ["/usr/bin/xcodebuild"], reason: "no such file")
        #expect(FailureMessage.text(for: error) == "error: \(error)")
        #expect(FailureMessage.text(for: AppPathError.noApplicationTarget(scheme: "Library", targets: ["Library"])) == #"error: the scheme "Library" builds no app; its targets: Library"#)
    }
}
