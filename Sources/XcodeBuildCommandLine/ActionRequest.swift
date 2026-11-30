package import System
package import XcodeBuild

/// Whether a run builds or tests, and how.
package enum ActionKind: Sendable, Hashable {
    /// `build`, or `build-for-testing` when `forTesting` is true.
    case build(forTesting: Bool)

    /// `test`, or `test-without-building` when `withoutBuilding` is true.
    case test(withoutBuilding: Bool)

    /// The xcodebuild action.
    package var buildAction: BuildAction {
        switch self {
        case .build(let forTesting):
            forTesting ? .buildForTesting : .build
        case .test(let withoutBuilding):
            withoutBuilding ? .testWithoutBuilding : .test
        }
    }

    /// Whether the action runs tests, which needs a destination that can run them.
    package var isTesting: Bool {
        if case .test = self {
            return true
        }
        return false
    }

    /// The action as the report's status line names it, the way xcodebuild does:
    /// `BUILD`, `TEST BUILD`, `TEST`, `TEST EXECUTE`.
    package var statusName: String {
        switch self {
        case .build(let forTesting):
            forTesting ? "TEST BUILD" : "BUILD"
        case .test(let withoutBuilding):
            withoutBuilding ? "TEST EXECUTE" : "TEST"
        }
    }
}

/// Everything the command line says about one build or test run.
package struct ActionRequest: Sendable, Hashable {
    package var kind: ActionKind

    /// The project or workspace; `.automatic` when the command line names neither.
    package var container: ProjectContainer

    package var scheme: String

    /// The build configuration, or `nil` for the scheme's.
    package var configuration: String?

    package var destination: DestinationRequest

    /// `--derived-data-path`, or `nil` for xcodebuild's default location.
    package var derivedDataPath: FilePath?

    /// `--jobs`, rendered as `-jobs`.
    package var jobCount: Int?

    /// `--parallel-testing-workers`, rendered as `-maximum-parallel-testing-workers`.
    package var parallelTestingWorkerCount: Int?

    package var onlyTesting: [String]

    package var skipTesting: [String]

    package var testPlan: String?

    /// The arguments after `--`, passed to xcodebuild last and unchanged.
    package var additionalArguments: [String]

    package init(
        kind: ActionKind,
        container: ProjectContainer = .automatic,
        scheme: String,
        configuration: String? = nil,
        destination: DestinationRequest = DestinationRequest(),
        derivedDataPath: FilePath? = nil,
        jobCount: Int? = nil,
        parallelTestingWorkerCount: Int? = nil,
        onlyTesting: [String] = [],
        skipTesting: [String] = [],
        testPlan: String? = nil,
        additionalArguments: [String] = []
    ) {
        self.kind = kind
        self.container = container
        self.scheme = scheme
        self.configuration = configuration
        self.destination = destination
        self.derivedDataPath = derivedDataPath
        self.jobCount = jobCount
        self.parallelTestingWorkerCount = parallelTestingWorkerCount
        self.onlyTesting = onlyTesting
        self.skipTesting = skipTesting
        self.testPlan = testPlan
        self.additionalArguments = additionalArguments
    }

    /// The xcodebuild command for this run.
    ///
    /// It skips the validation of package plugins and macros: a build that
    /// nobody watches can't answer Xcode's "trust and enable" prompt, so an
    /// untrusted macro in a dependency would otherwise fail it. Only machines
    /// whose Xcode defaults already skip the validation would build.
    package func makeBuildCommand(destination: DestinationSpecifier, resultBundlePath: FilePath) -> BuildCommand {
        var command = BuildCommand(actions: [kind.buildAction], container: container, scheme: scheme)
        command.configuration = configuration
        command.destinations = [destination]
        command.derivedDataPath = derivedDataPath
        command.resultBundlePath = resultBundlePath
        command.packageResolution.skipPackagePluginValidation = true
        command.packageResolution.skipMacroValidation = true
        command.jobs = jobCount
        command.testing.maximumParallelTestingWorkers = parallelTestingWorkerCount
        command.testing.onlyTesting = onlyTesting
        command.testing.skipTesting = skipTesting
        command.testing.testPlan = testPlan
        command.additionalArguments = additionalArguments
        return command
    }
}
