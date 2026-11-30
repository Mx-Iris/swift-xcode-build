import ArgumentParser
import System
import XcodeBuild
import XcodeBuildCommandLine

struct SchemesSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "schemes",
        abstract: "List the schemes, and for a project its targets and configurations."
    )

    @OptionGroup
    var container: ContainerOptions

    @Option(help: ArgumentHelp(
        "Where xcodebuild puts the derived data it writes while resolving packages. Without it, xcodebuild's default location.",
        valueName: "path"
    ))
    var derivedDataPath: String?

    @OptionGroup
    var report: ReportOptions

    func run() async throws {
        let listing: ListResult
        do {
            listing = try await SchemeListing(tool: CommandEnvironment.makeTool())
                .list(container: container.container, derivedDataPath: derivedDataPath.map { FilePath($0) })
        } catch {
            throw CommandEnvironment.fail(error)
        }
        switch report.output {
        case .text:
            CommandEnvironment.write(SchemeListing.text(listing))
        case .json:
            CommandEnvironment.write(try SchemeListing.json(listing))
        }
    }
}

struct AppPathSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "app-path",
        abstract: "Print where a build of a scheme puts its app.",
        discussion: "With more than one app, each line is <target>: <path>."
    )

    @OptionGroup
    var container: ContainerOptions

    @OptionGroup
    var destination: DestinationOptions

    @Option(help: "The scheme.")
    var scheme: String

    @Option(help: "The build configuration, such as Debug. Without it, the scheme's applies.")
    var configuration: String?

    @Option(help: ArgumentHelp("The derived data path the build used.", valueName: "path"))
    var derivedDataPath: String?

    @OptionGroup
    var report: ReportOptions

    func run() async throws {
        let applications: [ApplicationProduct]
        do {
            let resolved = try AppPathResolver.destination(for: destination.request)
            applications = try await AppPathResolver(tool: CommandEnvironment.makeTool()).applications(
                container: container.container,
                scheme: scheme,
                configuration: configuration,
                destination: resolved.specifier,
                derivedDataPath: derivedDataPath.map { FilePath($0) }
            )
        } catch {
            throw CommandEnvironment.fail(error)
        }
        switch report.output {
        case .text:
            CommandEnvironment.write(AppPathResolver.text(applications))
        case .json:
            CommandEnvironment.write(try AppPathResolver.json(applications))
        }
    }
}
