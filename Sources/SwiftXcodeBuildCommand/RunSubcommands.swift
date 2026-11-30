import ArgumentParser
import System
import XcodeBuildCommandLine

/// Where `report` and `compare` look for runs: the same place `build` and `test` keep them.
struct RunLocationOptions: ParsableArguments {
    @Option(help: ArgumentHelp(
        "The derived data path the runs used. Without it, the runs in the temporary directory.",
        valueName: "path"
    ))
    var derivedDataPath: String?

    var location: RunArtifactsLocation {
        RunArtifactsLocation(derivedDataPath: derivedDataPath.map { FilePath($0) }, temporaryDirectory: CommandEnvironment.temporaryDirectory)
    }
}

struct ReportSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "report",
        abstract: "Print the report of an earlier build or test again, without building."
    )

    @Argument(help: ArgumentHelp("The run: latest, latest~N, its name, or the path of one of its files.", valueName: "run"))
    var run: String = "latest"

    @OptionGroup
    var runLocation: RunLocationOptions

    @Flag(name: .customLong("warnings"), help: "List every warning rather than count them.")
    var listsWarnings = false

    @Flag(name: .customLong("timing"), help: "Add where the build spent its time: the slowest targets and tasks.")
    var readsTiming = false

    @OptionGroup
    var report: ReportOptions

    func run() async throws {
        let actionReport: ActionReport
        do {
            actionReport = try await SavedReports(location: runLocation.location).report(run, readsTiming: readsTiming)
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
    }
}

struct CompareSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compare",
        abstract: "Show what changed from one build or test to another: errors, warnings, failed tests, time."
    )

    @Argument(help: ArgumentHelp(
        "The earlier run: latest~N, its name, or the path of one of its files. Without it, the run before the newer one with the same action and scheme.",
        valueName: "older"
    ))
    var older: String?

    @Argument(help: ArgumentHelp("The later run.", valueName: "newer"))
    var newer: String = "latest"

    @OptionGroup
    var runLocation: RunLocationOptions

    @Flag(name: .customLong("timing"), help: "Also compare the task time of the slowest targets.")
    var readsTiming = false

    @OptionGroup
    var report: ReportOptions

    func run() async throws {
        let comparison: RunComparison
        do {
            let reports = SavedReports(location: runLocation.location)
            let newerReport = try await reports.report(newer, readsTiming: readsTiming)
            let olderReport = if let older {
                try await reports.report(older, readsTiming: readsTiming)
            } else {
                try await reports.previousReport(before: newerReport, readsTiming: readsTiming)
            }
            comparison = RunComparison(older: olderReport, newer: newerReport)
        } catch {
            throw CommandEnvironment.fail(error)
        }
        let renderer = RunComparisonRenderer(workingDirectory: CommandEnvironment.workingDirectory)
        switch report.output {
        case .text:
            CommandEnvironment.write(renderer.text(comparison))
        case .json:
            CommandEnvironment.write(try renderer.json(comparison))
        }
    }
}
