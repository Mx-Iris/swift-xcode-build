import ArgumentParser
import Foundation
import System
import XcodeBuild
import XcodeBuildCommandLine

/// `--workspace` and `--project`.
struct ContainerOptions: ParsableArguments {
    @Option(help: ArgumentHelp("The workspace to use.", valueName: "path"))
    var workspace: String?

    @Option(help: ArgumentHelp(
        "The project to use. Without --workspace or --project, xcodebuild uses the one in the current directory.",
        valueName: "path"
    ))
    var project: String?

    func validate() throws {
        if workspace != nil && project != nil {
            throw ValidationError("Pass --workspace or --project, not both.")
        }
    }

    var container: ProjectContainer {
        if let workspace {
            return .workspace(FilePath(workspace))
        }
        if let project {
            return .project(FilePath(project))
        }
        return .automatic
    }
}

/// `--platform` and the options that pick a device of it.
struct DestinationOptions: ParsableArguments {
    @Option(help: ArgumentHelp(
        "The platform: \(Platform.allCases.map(\.name).joined(separator: ", ")).",
        valueName: "platform"
    ))
    var platform: String = Platform.macOS.name

    @Option(help: ArgumentHelp(
        "The simulator, by name or UDID. Without it, the simulator with the newest OS is chosen, iPhones first.",
        valueName: "name-or-udid"
    ))
    var simulator: String?

    @Option(help: ArgumentHelp("The physical device, by name or UDID.", valueName: "name-or-udid"))
    var device: String?

    @Option(name: .customLong("os"), help: ArgumentHelp("The OS version of the simulator, such as 27.2.", valueName: "version"))
    var operatingSystemVersion: String?

    @Option(name: .customLong("arch"), help: ArgumentHelp("The architecture, such as arm64.", valueName: "architecture"))
    var architecture: String?

    func validate() throws {
        guard let platform = Platform(name: platform) else {
            throw ValidationError("Unknown platform \"\(platform)\"; use one of \(Platform.allCases.map(\.name).joined(separator: ", ")).")
        }
        if simulator != nil && platform.kind != .simulator {
            throw ValidationError("--simulator needs a simulator platform, such as \(Platform.iOSSimulator.name).")
        }
        if operatingSystemVersion != nil && platform.kind != .simulator {
            throw ValidationError("--os needs a simulator platform, such as \(Platform.iOSSimulator.name).")
        }
        if device != nil && platform.kind != .device {
            throw ValidationError("--device needs a device platform, such as \(Platform.iOS.name).")
        }
    }

    var request: DestinationRequest {
        DestinationRequest(
            platform: Platform(name: platform) ?? .macOS,
            simulator: simulator,
            device: device,
            operatingSystemVersion: operatingSystemVersion,
            architecture: architecture
        )
    }
}

/// The two forms a report or a listing can take.
enum ReportFormat: String, CaseIterable, ExpressibleByArgument {
    case text
    case json
}

/// `--output`.
struct ReportOptions: ParsableArguments {
    @Option(help: "How to print the result: text or json.")
    var output: ReportFormat = .text
}

/// What the subcommands share about the process they run in.
enum CommandEnvironment {
    /// A tool that runs the first xcodebuild in `PATH`.
    static func makeTool() -> XcodeBuildTool {
        XcodeBuildTool(executablePath: ExecutableLocator.xcodebuildPath(searchPath: ProcessInfo.processInfo.environment["PATH"]))
    }

    static var workingDirectory: FilePath {
        FilePath(FileManager.default.currentDirectoryPath)
    }

    static var temporaryDirectory: FilePath {
        FilePath(FileManager.default.temporaryDirectory.path(percentEncoded: false))
    }

    /// Prints the error and exits: with xcodebuild's status when a query
    /// failed, 1 when the question has no answer, and 70 when the command
    /// itself failed.
    static func fail(_ error: any Error) -> any Error {
        FileHandle.standardError.write(Data((FailureMessage.text(for: error) + "\n").utf8))
        if let error = error as? XcodeBuildError, error.code == .commandFailed, case .exited(let status)? = error.terminationStatus {
            return ExitCode(status)
        }
        if error is AppPathError || error is RunReferenceError {
            return ExitCode.failure
        }
        return ExitCode(70)
    }

    static func write(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }
}
