import Foundation
import System
import Testing
import TestingSupport
import XcodeBuild
import XcodeBuildCommandLine

struct `Build timing` {
    @Test(arguments: [
        ("Xcode-27.2", 3.2421029806137085, 49, 8, 23, 0.6259461641311646, 2.6878910064697266),
        ("Xcode-26.6", 3.397334933280945, 43, 10, 24, 0.7000422477722168, 2.865488052368164),
    ])
    func `a recorded build log gives the build time, the slowest targets, and the slowest tasks`(
        xcodeVersion: String,
        buildSeconds: Double,
        taskCount: Int,
        listedTaskCount: Int,
        targetTaskCount: Int,
        targetTaskSeconds: Double,
        targetSpanSeconds: Double
    ) async throws {
        let xcrun = try FakeXcodeBuild("cat '\(Fixtures.outputPath("log-build.json", recordedWith: xcodeVersion).string)'", named: "xcrun")
        defer { xcrun.remove() }

        let timing = BuildTiming(log: try await ResultBundleReader(xcrunPath: xcrun.executablePath).buildLog(at: "/tmp/run.xcresult"))

        #expect(timing.buildSeconds == buildSeconds)
        #expect(timing.taskCount == taskCount)
        let target = try #require(timing.slowestTargets.first)
        #expect(timing.slowestTargets.count == 1)
        #expect(target.name == "MinimalLibrary")
        #expect(target.taskCount == targetTaskCount)
        #expect(abs(target.taskSeconds - targetTaskSeconds) < 1e-9)
        #expect(abs(target.spanSeconds - targetSpanSeconds) < 1e-9)
        let slowestTask = try #require(timing.slowestTasks.first)
        #expect(slowestTask.title.hasPrefix("Build stat cache for "))
        #expect(slowestTask.targetName == nil)
        #expect(timing.slowestTasks.count == listedTaskCount, "only tasks of at least 0.05 seconds are listed")
        #expect(timing.slowestTasks[1].title == "Compiling Greeting.swift")
        #expect(timing.slowestTasks[1].targetName == "MinimalLibrary")
    }

    @Test func `targets rank by their task time, tasks without a target count only toward the build, and nested sections don't count twice`() throws {
        let log = try JSONDecoder().decode(BuildLog.self, from: Data(#"""
            {"duration": 10, "subsections": [
              {"title": "Build stat cache", "startTime": 100, "duration": 1},
              {"title": "Compiling A.swift, B.swift", "startTime": 100, "duration": 4,
               "commandInvocationDetails": {"commandDetails": "SwiftDriverJobDiscovery normal arm64 Compiling A.swift (in target 'Wide' from project 'App')"},
               "subsections": [{"title": "Compiling A.swift", "startTime": 100, "duration": 4}]},
              {"title": "Link Wide", "startTime": 108, "duration": 1,
               "commandInvocationDetails": {"commandDetails": "Ld /Build/Wide (in target 'Wide' from project 'App')"}},
              {"title": "Compiling Heavy.swift", "startTime": 101, "duration": 6,
               "commandInvocationDetails": {"commandDetails": "SwiftCompile normal arm64 Heavy.swift (in target 'Heavy' from project 'App')"}}
            ]}
            """#.utf8))

        let timing = BuildTiming(log: log)

        #expect(timing.taskCount == 4)
        #expect(timing.taskSeconds == 12)
        #expect(timing.parallelism == 1.2)
        #expect(timing.slowestTargets == [
            BuildTiming.Target(name: "Heavy", taskSeconds: 6, taskCount: 1, spanSeconds: 6),
            BuildTiming.Target(name: "Wide", taskSeconds: 5, taskCount: 2, spanSeconds: 9),
        ])
        #expect(timing.slowestTasks.map(\.title) == ["Compiling Heavy.swift", "Compiling A.swift, B.swift", "Build stat cache", "Link Wide"])
    }

    @Test func `--timing adds where the build spent its time, with the critical path from the target graph the run's log names`() async throws {
        let description = try TemporaryDirectory()
        defer { description.remove() }
        try FileManager.default.copyItem(
            atPath: Fixtures.outputPath("target-graph.txt", recordedWith: "Xcode-27.2").string,
            toPath: description.path.appending(TargetGraph.fileName).string
        )
        let run = try FakeRun(
            exitStatus: 0,
            extraScript: "echo 'Build description path: \(description.path.string)'",
            buildResults: .recorded("build-results-test-action.json"),
            buildLog: .recorded("log-build.json")
        )
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false), readsTiming: true)

        #expect(report.timing?.taskCount == 49)
        #expect(report.timing?.criticalPath?.steps.map(\.target) == [TargetIdentity(name: "MinimalLibrary", projectName: "MinimalPackage")])
        #expect(report.notices.isEmpty)
    }

    @Test(arguments: [
        ("", "no critical path: the run's log names no build description"),
        ("echo 'Build description path: /Gone/0123.xcbuilddata'", "no critical path: /Gone/0123.xcbuilddata/target-graph.txt is not there"),
    ])
    func `a target graph that can't be found leaves the critical path out and says so`(extraScript: String, notice: String) async throws {
        let run = try FakeRun(
            exitStatus: 0,
            extraScript: extraScript,
            buildResults: .recorded("build-results-test-action.json"),
            buildLog: .recorded("log-build.json")
        )
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false), readsTiming: true)

        #expect(report.timing?.taskCount == 49, "the rest of the timing stands")
        #expect(report.timing?.criticalPath == nil)
        #expect(report.notices.count == 1)
        #expect(report.notices.first?.hasPrefix(notice) == true, "\(report.notices)")
    }

    @Test func `a build log that can't be read leaves the timing out and says so`() async throws {
        let run = try FakeRun(exitStatus: 0, buildResults: .recorded("build-results-test-action.json"), buildLog: .failing)
        defer { run.remove() }

        let report = try await run.perform(.build(forTesting: false), readsTiming: true)

        #expect(report.timing == nil)
        #expect(report.notices.first?.hasPrefix("no timing: the build log could not be read") == true)
    }

    @Test func `tasks and targets that took next to no time aren't listed`() throws {
        let log = try JSONDecoder().decode(BuildLog.self, from: Data(#"""
            {"duration": 2, "subsections": [
              {"title": "Build stat cache", "startTime": 100, "duration": 1.5},
              {"title": "Process Info.plist", "startTime": 101, "duration": 0.01,
               "commandInvocationDetails": {"commandDetails": "ProcessInfoPlistFile (in target 'App' from project 'App')"}}
            ]}
            """#.utf8))

        let timing = BuildTiming(log: log)

        #expect(timing.slowestTasks.map(\.title) == ["Build stat cache"])
        #expect(timing.slowestTargets.isEmpty)
        #expect(timing.taskCount == 2)
    }

    @Test func `the timing section of the text report`() {
        let timing = BuildTiming(
            buildSeconds: 83,
            taskSeconds: 412.3,
            taskCount: 3429,
            slowestTargets: [
                BuildTiming.Target(name: "SFSymbols", taskSeconds: 52.1, taskCount: 12, spanSeconds: 60.2),
                BuildTiming.Target(name: "Widgets", taskSeconds: 1.2, taskCount: 1, spanSeconds: 1.2),
            ],
            slowestTasks: [
                BuildTiming.Task(title: "Compiling SFSymbols+SystemSymbolName.swift", targetName: "SFSymbols", seconds: 25.5),
                BuildTiming.Task(title: "Build stat cache", targetName: nil, seconds: 1.9),
            ]
        )
        let report = ActionReport(
            kind: .build(forTesting: false),
            scheme: "App",
            configuration: nil,
            destination: ResolvedDestination(specifier: .macOS(), displayName: "macOS"),
            terminationStatus: .exited(0),
            duration: .seconds(97),
            logPath: "/DerivedData/build.log",
            timing: timing
        )

        #expect(ActionReportRenderer().text(report) == """
            ** BUILD SUCCEEDED ** 1m37s · App · macOS
            timing: 1m23s building, 6m52s in 3429 tasks, 5.0× at once
            slowest targets:
              SFSymbols: 52.1s in 12 tasks, spanning 1m00s
              Widgets: 1.2s in 1 task, spanning 1.2s
            slowest tasks:
              25.5s Compiling SFSymbols+SystemSymbolName.swift [SFSymbols]
              1.9s Build stat cache
            log: /DerivedData/build.log

            """)
    }

    @Test func `the critical path is listed after the timing line`() {
        let step = { (name: String, delay: Double, end: Double, dependents: Int) in
            BuildTiming.CriticalPathStep(target: TargetIdentity(name: name, projectName: "App"), delaySeconds: delay, endSeconds: end, dependentCount: dependents)
        }
        let timing = BuildTiming(
            buildSeconds: 83,
            taskSeconds: 412.3,
            taskCount: 3429,
            slowestTargets: [],
            slowestTasks: [],
            criticalPath: BuildTiming.CriticalPath(
                targetCount: 4,
                startSeconds: 14.7,
                endSeconds: 82.6,
                steps: [step("Macros", 17.3, 45, 49), step("Core", 6.3, 51.3, 1), step("App", 6.8, 82.6, 0)],
                omittedStepCount: 1,
                omittedSeconds: 1.2
            )
        )

        #expect(ActionReportRenderer.timingLines(timing) == [
            "timing: 1m23s building, 6m52s in 3429 tasks, 5.0× at once",
            "critical path: 4 targets, done 1m22s into the build; the first task started at 14.7s",
            "  +17.3s  Macros (App), done at 45.0s, 49 targets wait on it",
            "  +6.3s   Core (App), done at 51.3s, 1 target waits on it",
            "  +6.8s   App (App), done at 1m22s",
            "  1 more step, 1.2s together",
        ])
        var startingAtOnce = timing
        startingAtOnce.criticalPath?.startSeconds = 0.01
        #expect(ActionReportRenderer.timingLines(startingAtOnce)[1] == "critical path: 4 targets, done 1m22s into the build",
                "a first task that starts with the build isn't worth a mention")
    }
}

struct `Saved runs` {
    @Test func `each run saves its full report, which reads back as the same report`() async throws {
        let run = try FakeRun(
            exitStatus: 65,
            buildResults: .recorded("build-results-test-action.json"),
            testSummary: .recorded("test-results-summary-failures.json"),
            testTree: .recorded("test-results-tests-failures.json")
        )
        defer { run.remove() }
        let report = try await run.perform(.test(withoutBuilding: false))

        let saved = try await SavedReports(location: run.location).report("latest")

        #expect(FileManager.default.fileExists(atPath: run.derivedData.path.appending("Logs/swift-xcode-build/test-20261130T021500Z.json").string))
        #expect(saved.kind == report.kind)
        #expect(saved.terminationStatus == .exited(65))
        #expect(saved.scheme == "App")
        #expect(saved.destination == report.destination)
        #expect(saved.tests == report.tests)
        #expect(saved.testFailures.map(\.identifier) == report.testFailures.map(\.identifier))
        #expect(saved.testFailures.map(\.location) == report.testFailures.map(\.location))
        #expect(saved.resultBundlePath == report.resultBundlePath)
        #expect(saved.logPath == report.logPath)
    }

    @Test func `a saved report keeps its critical path`() async throws {
        let description = try TemporaryDirectory()
        defer { description.remove() }
        try FileManager.default.copyItem(
            atPath: Fixtures.outputPath("target-graph.txt", recordedWith: "Xcode-27.2").string,
            toPath: description.path.appending(TargetGraph.fileName).string
        )
        let run = try FakeRun(
            exitStatus: 0,
            extraScript: "echo 'Build description path: \(description.path.string)'",
            buildResults: .recorded("build-results-test-action.json"),
            buildLog: .recorded("log-build.json")
        )
        defer { run.remove() }
        let report = try await run.perform(.build(forTesting: false), readsTiming: true)
        description.remove()

        let saved = try await SavedReports(location: run.location).report("latest", readsTiming: true)

        let criticalPath = try #require(report.timing?.criticalPath)
        #expect(saved.timing?.criticalPath?.steps.map(\.target) == criticalPath.steps.map(\.target))
        #expect(saved.timing?.criticalPath?.targetCount == criticalPath.targetCount)
        #expect(saved.notices == report.notices, "the saved critical path is used; the graph, since removed, isn't read again")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(ActionReportRenderer().json(saved).utf8)) as? [String: Any])
        let timing = try #require(object["timing"] as? [String: Any])
        let path = try #require(timing["criticalPath"] as? [String: Any])
        #expect(Set(path.keys) == ["targetCount", "startSeconds", "endSeconds", "steps", "omittedStepCount", "omittedSeconds"])
        let firstStep = try #require((path["steps"] as? [[String: Any]])?.first)
        #expect(Set(firstStep.keys) == ["target", "project", "delaySeconds", "endSeconds", "dependentCount"])
    }

    @Test func `a run ended by a signal reads back as interrupted`() async throws {
        let run = try FakeRun(exitStatus: 0, extraScript: "kill -TERM $$", buildResults: .failing)
        defer { run.remove() }
        _ = try await run.perform(.build(forTesting: false))

        let saved = try await SavedReports(location: run.location).report("latest")

        #expect(saved.terminationStatus == .signaled(SIGTERM))
    }

    @Test func `the saved report keeps every warning, whatever the run printed`() async throws {
        let unused = "file:///Work/Sources/Model.swift#StartingColumnNumber=8&StartingLineNumber=6"
        let run = try FakeRun(exitStatus: 0, buildResults: .inline("""
            {"errors": [], "warnings": [{"message": "Variable 'unused' was never used", "sourceURL": "\(unused)"}]}
            """))
        defer { run.remove() }
        _ = try await run.perform(.build(forTesting: false))

        let saved = try await SavedReports(location: run.location).report("latest")

        #expect(saved.warnings == [ReportedIssue(message: "Variable 'unused' was never used", location: SourceLocation(path: "/Work/Sources/Model.swift", line: 7, column: 9))])
    }

    @Test(arguments: [
        ("latest", "test-20261130T030000Z"),
        ("latest~1", "build-20261130T020000Z-2"),
        ("latest~2", "build-20261130T020000Z"),
        ("build-20261130T020000Z", "build-20261130T020000Z"),
    ])
    func `a run is named as latest, latest~N, or its name`(reference: String, name: String) throws {
        let directory = try runDirectory(["build-20261130T020000Z", "build-20261130T020000Z-2", "test-20261130T030000Z"])
        defer { directory.remove() }

        #expect(try directory.location.resolve(reference).name == name)
    }

    @Test func `a path to any of a run's files names that run, wherever it is`() throws {
        let location = RunArtifactsLocation(derivedDataPath: "/Elsewhere", temporaryDirectory: "/tmp")
        let run = try location.resolve("/DerivedData/Logs/swift-xcode-build/test-20261130T030000Z.xcresult")
        #expect(run.name == "test-20261130T030000Z")
        #expect(run.reportPath == "/DerivedData/Logs/swift-xcode-build/test-20261130T030000Z.json")
    }

    @Test func `a run that isn't there is an error that says what is`() throws {
        let directory = try runDirectory(["build-20261130T020000Z", "test-20261130T030000Z"])
        defer { directory.remove() }

        #expect(throws: RunReferenceError.unknownRun(reference: "test-1", availableRuns: ["build-20261130T020000Z", "test-20261130T030000Z"])) {
            try directory.location.resolve("test-1")
        }
        #expect(throws: RunReferenceError.tooFewRuns(reference: "latest~2", runCount: 2)) {
            try directory.location.resolve("latest~2")
        }
        let empty = RunArtifactsLocation(derivedDataPath: directory.path.appending("empty"), temporaryDirectory: "/tmp")
        #expect(throws: RunReferenceError.self) {
            try empty.resolve("latest")
        }
    }

    @Test func `a run without a saved report is an error`() async throws {
        let directory = try runDirectory(["build-20261130T020000Z"], savesReports: false)
        defer { directory.remove() }

        await #expect(throws: RunReferenceError.noSavedReport(run: "build-20261130T020000Z")) {
            try await SavedReports(location: directory.location).report("latest")
        }
    }

    @Test func `pruning removes a run's saved report with the rest of the run`() throws {
        let directory = try runDirectory((10...25).map { "test-20261130T00\($0)00Z" })
        defer { directory.remove() }

        _ = try directory.location.allocate(action: "test", at: Date(timeIntervalSince1970: 1_796_004_900))

        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.location.directory.string)
        #expect(remaining.filter { $0.hasSuffix(".json") }.count == 9)
        #expect(remaining.count == 18)
    }

    /// A derived data directory with runs that have a log and, unless told otherwise, a saved report.
    private func runDirectory(_ names: [String], savesReports: Bool = true) throws -> (path: FilePath, location: RunArtifactsLocation, remove: () -> Void) {
        let directory = try TemporaryDirectory()
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")
        try FileManager.default.createDirectory(atPath: location.directory.string, withIntermediateDirectories: true)
        for name in names {
            let run = RunArtifacts(directory: location.directory, name: name)
            try Data().write(to: URL(filePath: run.logPath.string))
            if savesReports {
                try Data("{}".utf8).write(to: URL(filePath: run.reportPath.string))
            }
        }
        return (directory.path, location, directory.remove)
    }
}

struct `Comparing runs` {
    @Test func `without an older run named, the newer one is compared with the run before it of the same action and scheme`() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")
        try FileManager.default.createDirectory(atPath: location.directory.string, withIntermediateDirectories: true)
        let runs = [
            ("test-20261130T010000Z", ActionKind.test(withoutBuilding: false), "App"),
            ("build-20261130T020000Z", .build(forTesting: false), "App"),
            ("test-20261130T030000Z", .test(withoutBuilding: false), "Other"),
            ("test-20261130T040000Z", .test(withoutBuilding: false), "App"),
        ]
        for (name, kind, scheme) in runs {
            let artifacts = RunArtifacts(directory: location.directory, name: name)
            var saved = report(name, exitStatus: 0, seconds: 1)
            saved.kind = kind
            saved.scheme = scheme
            saved.logPath = artifacts.logPath
            try saved.savedJSON().write(to: URL(filePath: artifacts.reportPath.string))
        }
        let reports = SavedReports(location: location)

        let newer = try await reports.report("latest")
        let older = try await reports.previousReport(before: newer)

        #expect(older.runName == "test-20261130T010000Z")
    }

    @Test func `with no earlier run of the same action and scheme, there is nothing to compare`() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")
        try FileManager.default.createDirectory(atPath: location.directory.string, withIntermediateDirectories: true)
        let artifacts = RunArtifacts(directory: location.directory, name: "build-20261130T020000Z")
        var saved = report("build-20261130T020000Z", exitStatus: 0, seconds: 1)
        saved.logPath = artifacts.logPath
        try saved.savedJSON().write(to: URL(filePath: artifacts.reportPath.string))
        let reports = SavedReports(location: location)

        let newer = try await reports.report("latest")
        await #expect(throws: RunReferenceError.noEarlierRun(run: "build-20261130T020000Z")) {
            try await reports.previousReport(before: newer)
        }
    }

    func report(
        _ name: String,
        exitStatus: Int32,
        seconds: Int,
        errors: [ReportedIssue] = [],
        warnings: [ReportedIssue] = [],
        tests: TestCounts? = nil,
        failures: [TestFailure] = [],
        timing: BuildTiming? = nil
    ) -> ActionReport {
        ActionReport(
            kind: .test(withoutBuilding: false),
            scheme: "App",
            configuration: nil,
            destination: ResolvedDestination(specifier: .macOS(), displayName: "macOS"),
            terminationStatus: .exited(exitStatus),
            duration: .seconds(seconds),
            errors: errors,
            warnings: warnings,
            warningCount: warnings.count,
            tests: tests,
            testFailures: failures,
            logPath: FilePath("/DerivedData/Logs/swift-xcode-build/\(name).log"),
            timing: timing
        )
    }

    func issue(_ message: String, _ file: String, line: Int) -> ReportedIssue {
        ReportedIssue(message: message, location: SourceLocation(path: FilePath(file), line: line, column: 1))
    }

    func failure(_ identifier: String, line: Int = 10) -> TestFailure {
        TestFailure(testName: identifier, failureText: "Expectation failed", location: SourceLocation(path: "/Work/Tests/Tests.swift", line: line))
    }

    @Test func `a comparison lists fixed and new errors, new and gone warnings, and tests that changed`() {
        let older = report(
            "test-20261130T020000Z", exitStatus: 65, seconds: 72,
            errors: [issue("Cannot find 'session' in scope", "/Work/Sources/Login.swift", line: 42)],
            warnings: [issue("Variable 'unused' was never used", "/Work/Sources/Model.swift", line: 7), issue("Deprecated", "/Work/Sources/Old.swift", line: 3)],
            tests: TestCounts(total: 3, passed: 1, failed: 2, skipped: 0, expectedFailures: 0),
            failures: [failure("AppTests/A/testOne()"), failure("AppTests/A/testTwo()")]
        )
        let newer = report(
            "test-20261130T030000Z", exitStatus: 65, seconds: 58,
            errors: [issue("Missing return", "/Work/Sources/Login.swift", line: 50)],
            warnings: [issue("Variable 'unused' was never used", "/Work/Sources/Model.swift", line: 9), issue("Unreachable code", "/Work/Sources/New.swift", line: 1)],
            tests: TestCounts(total: 3, passed: 1, failed: 2, skipped: 0, expectedFailures: 0),
            failures: [failure("AppTests/A/testTwo()"), failure("AppTests/B/testThree()")]
        )

        let comparison = RunComparison(older: older, newer: newer)

        #expect(comparison.fixedErrors.map(\.message) == ["Cannot find 'session' in scope"])
        #expect(comparison.newErrors.map(\.message) == ["Missing return"])
        #expect(comparison.goneWarnings.map(\.message) == ["Deprecated"])
        #expect(comparison.newWarnings.map(\.message) == ["Unreachable code"])
        #expect(comparison.nowFailingTests.map(\.identifier) == ["AppTests/B/testThree()"])
        #expect(comparison.nowPassingTests == ["AppTests/A/testOne()"])
    }

    @Test func `failed tests aren't called passing when the newer run ran no tests`() {
        let older = report("test-20261130T020000Z", exitStatus: 65, seconds: 10, tests: TestCounts(total: 1, passed: 0, failed: 1, skipped: 0, expectedFailures: 0), failures: [failure("AppTests/A/testOne()")])
        let newer = report("test-20261130T030000Z", exitStatus: 65, seconds: 5, errors: [issue("Missing return", "/Work/Sources/A.swift", line: 1)])

        #expect(RunComparison(older: older, newer: newer).nowPassingTests.isEmpty)
    }

    @Test func `the text form of a comparison`() {
        let older = report(
            "test-20261130T020000Z", exitStatus: 65, seconds: 72,
            errors: [issue("Cannot find 'session' in scope", "/Work/Sources/Login.swift", line: 42)],
            tests: TestCounts(total: 3, passed: 2, failed: 1, skipped: 0, expectedFailures: 0),
            failures: [failure("AppTests/A/testOne()")],
            timing: BuildTiming(buildSeconds: 60, taskSeconds: 200, taskCount: 100, slowestTargets: [
                BuildTiming.Target(name: "App", taskSeconds: 40, taskCount: 50, spanSeconds: 45),
                BuildTiming.Target(name: "Core", taskSeconds: 20, taskCount: 50, spanSeconds: 25),
            ], slowestTasks: [])
        )
        let newer = report(
            "test-20261130T030000Z", exitStatus: 0, seconds: 58,
            tests: TestCounts(total: 3, passed: 3, failed: 0, skipped: 0, expectedFailures: 0),
            timing: BuildTiming(buildSeconds: 50, taskSeconds: 180, taskCount: 90, slowestTargets: [
                BuildTiming.Target(name: "App", taskSeconds: 30, taskCount: 45, spanSeconds: 35),
                BuildTiming.Target(name: "Widgets", taskSeconds: 5, taskCount: 45, spanSeconds: 6),
            ], slowestTasks: [])
        )

        let text = RunComparisonRenderer(workingDirectory: "/Work").text(RunComparison(older: older, newer: newer))

        #expect(text == """
            older: test-20261130T020000Z · App · macOS · FAILED (exit 65)
            newer: test-20261130T030000Z · App · macOS · SUCCEEDED
            duration: 1m12s → 58.0s (-14.0s)
            errors: 1 → 0
              fixed: Sources/Login.swift: Cannot find 'session' in scope
            warnings: 0 → 0
            tests: 2 passed, 1 failed → 3 passed, 0 failed
              now passing: AppTests/A/testOne()
            target task time:
              App: 40.0s → 30.0s (-10.0s)
              Core: 20.0s → –
              Widgets: – → 5.0s

            """)
    }

    @Test func `the JSON form of a comparison`() throws {
        let older = report("test-20261130T020000Z", exitStatus: 65, seconds: 72, errors: [issue("Cannot find 'session' in scope", "/Work/Sources/Login.swift", line: 42)])
        let newer = report("test-20261130T030000Z", exitStatus: 0, seconds: 58)

        let json = try RunComparisonRenderer().json(RunComparison(older: older, newer: newer))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])

        #expect(Set(object.keys) == ["schemaVersion", "older", "newer", "errors", "warnings", "tests", "targets"])
        #expect((object["older"] as? [String: Any])?["run"] as? String == "test-20261130T020000Z")
        let errors = try #require(object["errors"] as? [String: Any])
        #expect((errors["gone"] as? [[String: Any]])?.first?["file"] as? String == "/Work/Sources/Login.swift")
        #expect((errors["new"] as? [Any])?.isEmpty == true)
    }
}

struct `Critical path` {
    private static func target(_ name: String) -> TargetIdentity {
        TargetIdentity(name: name, projectName: "App")
    }

    /// A task of `target` from `start` to `end`, in seconds.
    private static func task(_ target: String, from start: Double, to end: Double) -> BuildLogSection {
        BuildLogSection(title: "Compiling \(target)", startTime: start, duration: end - start, targetName: target, projectName: "App")
    }

    private static func graph(_ dependencies: [String: [String]]) -> TargetGraph {
        TargetGraph(dependencies: Dictionary(uniqueKeysWithValues: dependencies.map { name, dependencyNames in
            (target(name), Set(dependencyNames.map(target)))
        }))
    }

    @Test(arguments: [("Xcode-27.2", 1796011891.92), ("Xcode-26.6", 1796011896.897)])
    func `the build log gives each task's project and the build's start, and a recorded build has a critical path`(
        xcodeVersion: String,
        startTime: Double
    ) async throws {
        let xcrun = try FakeXcodeBuild("cat '\(Fixtures.outputPath("log-build.json", recordedWith: xcodeVersion).string)'", named: "xcrun")
        defer { xcrun.remove() }
        let log = try await ResultBundleReader(xcrunPath: xcrun.executablePath).buildLog(at: "/tmp/run.xcresult")
        let graph = try TargetGraph(contentsOf: Fixtures.outputPath("target-graph.txt", recordedWith: xcodeVersion))

        let timing = BuildTiming(log: log, targetGraph: graph)

        #expect(log.startTime == startTime)
        let compile = try #require(log.subsections.first { $0.title == "Compiling Greeting.swift" })
        #expect(compile.targetName == "MinimalLibrary")
        #expect(compile.projectName == "MinimalPackage")
        let criticalPath = try #require(timing.criticalPath)
        #expect(criticalPath.targetCount == 1)
        #expect(criticalPath.steps.map(\.target) == [TargetIdentity(name: "MinimalLibrary", projectName: "MinimalPackage")])
    }

    @Test func `the critical path follows the dependency that finished last, back from the target that finished last`() throws {
        let log = BuildLog(duration: 20, subsections: [
            Self.task("Core", from: 0, to: 10),
            Self.task("Other", from: 0, to: 12),
            Self.task("Feature", from: 1, to: 15),
            Self.task("App", from: 2, to: 20),
        ])
        let graph = Self.graph(["App": ["Feature", "Other"], "Feature": ["Core"], "Other": [], "Core": []])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph).criticalPath)

        #expect(criticalPath.steps.map(\.target.name) == ["Core", "Feature", "App"])
        #expect(criticalPath.targetCount == 3)
    }

    @Test func `a dependency that did no work is looked through to the targets it depends on`() throws {
        let log = BuildLog(duration: 20, subsections: [
            Self.task("Core", from: 0, to: 10),
            Self.task("App", from: 0, to: 20),
        ])
        let graph = Self.graph(["App": ["Umbrella"], "Umbrella": ["Core"], "Core": []])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph).criticalPath)

        #expect(criticalPath.steps.map(\.target.name) == ["Core", "App"])
    }

    @Test func `a dependency that finished after the target isn't one it waited on`() throws {
        let log = BuildLog(duration: 20, subsections: [
            Self.task("Core", from: 0, to: 8),
            Self.task("Feature", from: 0, to: 12),
            Self.task("App", from: 0, to: 15),
            Self.task("Signed", from: 0, to: 16),
            Self.task("Top", from: 0, to: 19),
        ])
        let graph = Self.graph(["Top": ["App"], "App": ["Feature", "Signed"], "Feature": ["Core"], "Signed": [], "Core": []])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph).criticalPath)

        #expect(criticalPath.steps.map(\.target.name) == ["Core", "Feature", "App", "Top"], "App finished before Signed did, so it waited on Feature")
        #expect(criticalPath.steps.allSatisfy { $0.delaySeconds >= 0 })
    }

    @Test func `each step's delay is the time from the step before it finished, and the first step's from the first task`() throws {
        let log = BuildLog(startTime: 90, duration: 20, subsections: [
            Self.task("Core", from: 100, to: 104),
            Self.task("App", from: 101, to: 109),
        ])
        let graph = Self.graph(["App": ["Core"], "Core": []])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph).criticalPath)

        #expect(criticalPath.startSeconds == 10)
        #expect(criticalPath.endSeconds == 19)
        #expect(criticalPath.steps.map(\.delaySeconds) == [4, 5])
        #expect(criticalPath.steps.map(\.endSeconds) == [14, 19])
    }

    @Test func `only the steps that held the build up longest are listed, in path order, and the rest are counted`() throws {
        let log = BuildLog(duration: 10, subsections: [
            Self.task("First", from: 0, to: 1),
            Self.task("Second", from: 0, to: 6),
            Self.task("Third", from: 0, to: 6.01),
            Self.task("Fourth", from: 0, to: 9.01),
        ])
        let graph = Self.graph(["Fourth": ["Third"], "Third": ["Second"], "Second": ["First"], "First": []])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph, listedCount: 2).criticalPath)

        #expect(criticalPath.steps.map(\.target.name) == ["Second", "Fourth"])
        #expect(criticalPath.targetCount == 4)
        #expect(criticalPath.omittedStepCount == 2)
        #expect(abs(criticalPath.omittedSeconds - 1.01) < 1e-9)
    }

    @Test func `a step says how many targets of the build wait on it`() throws {
        let log = BuildLog(duration: 10, subsections: [
            Self.task("Core", from: 0, to: 4),
            Self.task("Feature", from: 0, to: 6),
            Self.task("Tests", from: 0, to: 5),
            Self.task("App", from: 0, to: 9),
        ])
        let graph = Self.graph(["App": ["Feature"], "Feature": ["Core"], "Tests": ["Core"], "Core": [], "Unbuilt": ["Core"]])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph).criticalPath)

        #expect(criticalPath.steps.map(\.dependentCount) == [3, 1, 0])
    }

    @Test func `targets missing from the graph take no part`() throws {
        let log = BuildLog(duration: 10, subsections: [
            Self.task("Core", from: 0, to: 4),
            Self.task("App", from: 0, to: 6),
            Self.task("Stray", from: 0, to: 9),
        ])
        let graph = Self.graph(["App": ["Core"], "Core": []])

        let criticalPath = try #require(BuildTiming(log: log, targetGraph: graph).criticalPath)

        #expect(criticalPath.steps.map(\.target.name) == ["Core", "App"])
        #expect(BuildTiming(log: BuildLog(duration: 10, subsections: [Self.task("Stray", from: 0, to: 9)]), targetGraph: graph).criticalPath == nil)
    }

    @Test func `without a graph there is no critical path and the rest of the timing stands`() {
        let log = BuildLog(duration: 10, subsections: [Self.task("Core", from: 0, to: 4), Self.task("App", from: 0, to: 6)])

        let withGraph = BuildTiming(log: log, targetGraph: Self.graph(["App": ["Core"], "Core": []]))
        let withoutGraph = BuildTiming(log: log)

        #expect(withoutGraph.criticalPath == nil)
        #expect(withGraph.criticalPath != nil)
        var withGraphWithoutPath = withGraph
        withGraphWithoutPath.criticalPath = nil
        #expect(withGraphWithoutPath == withoutGraph)
    }
}
