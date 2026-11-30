import ArgumentParser
import System
import XcodeBuildCommandLine

/// The options `build` and `test` share.
struct ActionOptions: ParsableArguments {
    @Option(help: "The scheme.")
    var scheme: String

    @Option(help: "The build configuration, such as Debug. Without it, the scheme's applies.")
    var configuration: String?

    @Option(help: ArgumentHelp(
        "Where xcodebuild puts derived data, and this command the result bundles and logs. Without it, xcodebuild's default location.",
        valueName: "path"
    ))
    var derivedDataPath: String?

    @Option(help: ArgumentHelp("The most build operations to run at once (-jobs).", valueName: "count"))
    var jobs: Int?

    @Flag(name: .customLong("warnings"), help: "List every warning rather than count them.")
    var listsWarnings = false

    @Flag(name: .customLong("verbose"), help: "Also write xcodebuild's log to standard error while it runs.")
    var echoesLog = false

    @Flag(name: .customLong("timing"), help: "Add where the build spent its time: the slowest targets and tasks.")
    var readsTiming = false

    @OptionGroup
    var report: ReportOptions

    func validate() throws {
        if let jobs, jobs < 1 {
            throw ValidationError("--jobs must be at least 1.")
        }
    }

    /// Runs a request and prints its report; exits with xcodebuild's status when it failed.
    func perform(_ request: ActionRequest) async throws {
        let runner = ActionRunner(
            tool: CommandEnvironment.makeTool(),
            temporaryDirectory: CommandEnvironment.temporaryDirectory,
            logEchoDestination: echoesLog ? .standardError : nil,
            statusDestination: .standardError,
            readsTiming: readsTiming
        )
        let actionReport: ActionReport
        do {
            actionReport = try await runner.perform(request)
        } catch {
            throw CommandEnvironment.fail(error)
        }
        let renderer = ActionReportRenderer(listsWarnings: listsWarnings, workingDirectory: CommandEnvironment.workingDirectory)
        switch report.output {
        case .text:
            CommandEnvironment.write(renderer.text(actionReport))
        case .json:
            CommandEnvironment.write(try renderer.json(actionReport))
        }
        if !actionReport.succeeded {
            throw ExitCode(actionReport.exitStatus)
        }
    }
}

struct BuildSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Build a scheme and report its errors and warnings."
    )

    @OptionGroup
    var container: ContainerOptions

    @OptionGroup
    var destination: DestinationOptions

    @OptionGroup
    var action: ActionOptions

    @Flag(name: .customLong("for-testing"), help: "Build for testing (build-for-testing).")
    var buildsForTesting = false

    @Argument(parsing: .postTerminator, help: "Arguments for xcodebuild, after --, passed last and unchanged.")
    var xcodebuildArguments: [String] = []

    var request: ActionRequest {
        ActionRequest(
            kind: .build(forTesting: buildsForTesting),
            container: container.container,
            scheme: action.scheme,
            configuration: action.configuration,
            destination: destination.request,
            derivedDataPath: action.derivedDataPath.map { FilePath($0) },
            jobCount: action.jobs,
            additionalArguments: xcodebuildArguments
        )
    }

    func run() async throws {
        try await action.perform(request)
    }
}

struct TestSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test",
        abstract: "Test a scheme and report its errors, warnings, and failed tests."
    )

    @OptionGroup
    var container: ContainerOptions

    @OptionGroup
    var destination: DestinationOptions

    @OptionGroup
    var action: ActionOptions

    @Option(help: ArgumentHelp("Run only this test, such as AppTests/LoginTests/testLogin(). Can repeat.", valueName: "identifier"))
    var onlyTesting: [String] = []

    @Option(help: ArgumentHelp("Skip this test. Can repeat.", valueName: "identifier"))
    var skipTesting: [String] = []

    @Option(help: ArgumentHelp("The scheme's test plan to use.", valueName: "name"))
    var testPlan: String?

    @Flag(name: .customLong("without-building"), help: "Run tests built before (test-without-building).")
    var runsWithoutBuilding = false

    @Option(name: .customLong("parallel-testing-workers"), help: ArgumentHelp(
        "The most test runners to run at once (-maximum-parallel-testing-workers).",
        valueName: "count"
    ))
    var parallelTestingWorkerCount: Int?

    @Argument(parsing: .postTerminator, help: "Arguments for xcodebuild, after --, passed last and unchanged.")
    var xcodebuildArguments: [String] = []

    func validate() throws {
        if let platform = Platform(name: destination.platform), platform.kind == .device, destination.device == nil {
            throw ValidationError("Testing on --platform \(platform.name) needs --device <name-or-udid>.")
        }
        if let parallelTestingWorkerCount, parallelTestingWorkerCount < 1 {
            throw ValidationError("--parallel-testing-workers must be at least 1.")
        }
    }

    var request: ActionRequest {
        ActionRequest(
            kind: .test(withoutBuilding: runsWithoutBuilding),
            container: container.container,
            scheme: action.scheme,
            configuration: action.configuration,
            destination: destination.request,
            derivedDataPath: action.derivedDataPath.map { FilePath($0) },
            jobCount: action.jobs,
            parallelTestingWorkerCount: parallelTestingWorkerCount,
            onlyTesting: onlyTesting,
            skipTesting: skipTesting,
            testPlan: testPlan,
            additionalArguments: xcodebuildArguments
        )
    }

    func run() async throws {
        try await action.perform(request)
    }
}
