package import System
package import XcodeBuild

/// Lists the schemes of a project or workspace, keeping xcodebuild out of
/// the default derived data when a derived data path is given.
package struct SchemeListing: Sendable {
    package var tool: XcodeBuildTool

    package init(tool: XcodeBuildTool) {
        self.tool = tool
    }

    /// The listing of a project or workspace.
    ///
    /// `-list` resolves packages and so writes derived data, but xcodebuild
    /// only accepts `-derivedDataPath` with a scheme; the
    /// `IDECustomDerivedDataLocation` user default moves it instead.
    package func list(container: ProjectContainer, derivedDataPath: FilePath?) async throws -> ListResult {
        try await tool.run(Self.command(container: container, derivedDataPath: derivedDataPath))
    }

    package static func command(container: ProjectContainer, derivedDataPath: FilePath?) -> ListCommand {
        var command = ListCommand(container)
        if let derivedDataPath {
            command.userDefaults["IDECustomDerivedDataLocation"] = derivedDataPath.string
        }
        return command
    }

    /// The listing as lines of text: the schemes, and for a project its targets and configurations.
    package static func text(_ listing: ListResult) -> String {
        var lines: [String] = []
        func section(_ title: String, _ names: [String]) {
            lines.append(title + ":")
            lines += names.map { "  " + $0 }
        }
        section("schemes", listing.schemes)
        if case .project(let project) = listing {
            section("targets", project.targets)
            section("configurations", project.configurations)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The listing as a JSON object.
    package static func json(_ listing: ListResult) throws -> String {
        struct Listing: Encodable {
            var name: String
            var kind: String
            var schemes: [String]
            var targets: [String]?
            var configurations: [String]?
        }
        let value: Listing
        switch listing {
        case .project(let project):
            value = Listing(name: project.name, kind: "project", schemes: project.schemes, targets: project.targets, configurations: project.configurations)
        case .workspace(let workspace):
            value = Listing(name: workspace.name, kind: "workspace", schemes: workspace.schemes)
        }
        return try ActionReportRenderer.encode(value)
    }
}

/// An app a scheme builds, and where the build puts it.
package struct ApplicationProduct: Sendable, Hashable {
    package var target: String
    package var path: FilePath

    package init(target: String, path: FilePath) {
        self.target = target
        self.path = path
    }
}

/// Why `app-path` has no answer.
package enum AppPathError: Error, Hashable, CustomStringConvertible {
    case noApplicationTarget(scheme: String, targets: [String])

    package var description: String {
        switch self {
        case .noApplicationTarget(let scheme, let targets):
            "the scheme \"\(scheme)\" builds no app; its targets: \(targets.joined(separator: ", "))"
        }
    }
}

/// Finds where a build puts the apps of a scheme, from its build settings.
package struct AppPathResolver: Sendable {
    package var tool: XcodeBuildTool

    package init(tool: XcodeBuildTool) {
        self.tool = tool
    }

    /// The apps a scheme builds for a destination.
    package func applications(
        container: ProjectContainer,
        scheme: String,
        configuration: String?,
        destination: DestinationSpecifier,
        derivedDataPath: FilePath?
    ) async throws -> [ApplicationProduct] {
        var command = ShowBuildSettingsCommand(container: container, scheme: scheme)
        command.configuration = configuration
        command.destinations = [destination]
        command.derivedDataPath = derivedDataPath
        let settings = try await tool.run(command)
        let applications = Self.applications(in: settings)
        if applications.isEmpty {
            throw AppPathError.noApplicationTarget(scheme: scheme, targets: settings.map(\.target))
        }
        return applications
    }

    /// The targets whose product type is an application (including watch
    /// apps and the like), at `TARGET_BUILD_DIR/FULL_PRODUCT_NAME`.
    package static func applications(in settings: [TargetBuildSettings]) -> [ApplicationProduct] {
        settings.compactMap { target in
            guard let productType = target["PRODUCT_TYPE"], productType.hasPrefix("com.apple.product-type.application"),
                let directory = target["TARGET_BUILD_DIR"] ?? target["BUILT_PRODUCTS_DIR"],
                let productName = target["FULL_PRODUCT_NAME"]
            else {
                return nil
            }
            return ApplicationProduct(target: target.target, path: FilePath(directory).appending(productName))
        }
    }

    /// One path when there is one app; `<target>: <path>` lines otherwise.
    package static func text(_ applications: [ApplicationProduct]) -> String {
        if applications.count == 1 {
            return applications[0].path.string + "\n"
        }
        return applications.map { "\($0.target): \($0.path.string)" }.joined(separator: "\n") + "\n"
    }

    /// A JSON array of `{"target": …, "path": …}` objects.
    package static func json(_ applications: [ApplicationProduct]) throws -> String {
        struct Application: Encodable {
            var target: String
            var path: String
        }
        return try ActionReportRenderer.encode(applications.map { Application(target: $0.target, path: $0.path.string) })
    }

    /// The destination `app-path` asks for settings with. Without a named
    /// simulator or device a generic destination does: the products of a
    /// platform go to the same directory whichever device it is.
    package static func destination(for request: DestinationRequest) throws -> ResolvedDestination {
        if let destination = try DestinationResolver.explicitDestination(for: request, isTesting: false) {
            return destination
        }
        let platformName = request.platform.destinationPlatformName
        return ResolvedDestination(specifier: .generic(DestinationPlatform(rawValue: platformName)), displayName: "any \(platformName) device")
    }
}

