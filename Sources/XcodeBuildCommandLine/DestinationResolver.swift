package import System
package import XcodeBuild

/// What the command line says about where to build or test.
package struct DestinationRequest: Sendable, Hashable {
    package var platform: Platform

    /// The simulator, by name or UDID (`--simulator`).
    package var simulator: String?

    /// The physical device, by name or UDID (`--device`).
    package var device: String?

    /// The OS version of the simulator, such as `27.2` (`--os`).
    package var operatingSystemVersion: String?

    /// The architecture, such as `arm64` (`--arch`).
    package var architecture: String?

    package init(
        platform: Platform = .macOS,
        simulator: String? = nil,
        device: String? = nil,
        operatingSystemVersion: String? = nil,
        architecture: String? = nil
    ) {
        self.platform = platform
        self.simulator = simulator
        self.device = device
        self.operatingSystemVersion = operatingSystemVersion
        self.architecture = architecture
    }
}

/// The run destination a build or a test uses, and how to describe it.
package struct ResolvedDestination: Sendable, Hashable {
    /// What to pass to `-destination`.
    package var specifier: DestinationSpecifier

    /// The destination as the report names it, such as `iPhone 17 Pro (iOS 27.2)`.
    package var displayName: String

    /// Whether the simulator was chosen because the command line named none.
    package var wasChosenAutomatically: Bool

    package init(specifier: DestinationSpecifier, displayName: String, wasChosenAutomatically: Bool = false) {
        self.specifier = specifier
        self.displayName = displayName
        self.wasChosenAutomatically = wasChosenAutomatically
    }
}

/// Why no run destination could be chosen.
package enum DestinationResolutionError: Error, Hashable, CustomStringConvertible {
    /// Tests on a physical device need `--device`; a generic destination can't run them.
    case deviceRequiredForTesting(Platform)

    /// The scheme lists no simulator of the platform (and OS version).
    case noAvailableSimulator(platformName: String, operatingSystemVersion: String?, availableDestinations: [String])

    package var description: String {
        switch self {
        case .deviceRequiredForTesting(let platform):
            return "testing on --platform \(platform.name) needs --device <name-or-udid>"
        case .noAvailableSimulator(let platformName, let operatingSystemVersion, let availableDestinations):
            var text = "the scheme has no \(platformName) destination"
            if let operatingSystemVersion {
                text += " with OS \(operatingSystemVersion)"
            }
            if availableDestinations.isEmpty {
                return text
            }
            return text + "; available destinations:\n" + availableDestinations.map { "  " + $0 }.joined(separator: "\n")
        }
    }
}

/// Turns a ``DestinationRequest`` into a run destination, asking xcodebuild
/// for the scheme's simulators when the command line names none.
package struct DestinationResolver: Sendable {
    package var tool: XcodeBuildTool

    package init(tool: XcodeBuildTool) {
        self.tool = tool
    }

    /// The destination for a request.
    ///
    /// - Parameter isTesting: Whether the destination runs tests, which a
    ///   generic device destination can't.
    package func resolve(
        _ request: DestinationRequest,
        isTesting: Bool,
        container: ProjectContainer,
        scheme: String,
        derivedDataPath: FilePath?
    ) async throws -> ResolvedDestination {
        if let destination = try Self.explicitDestination(for: request, isTesting: isTesting) {
            return destination
        }
        var command = ShowDestinationsCommand(container: container, scheme: scheme)
        command.derivedDataPath = derivedDataPath
        let destinations = try await tool.run(command)
        return try Self.automaticSimulator(for: request, from: destinations)
    }

    /// The destination the command line names, or `nil` when a simulator has to be chosen.
    package static func explicitDestination(for request: DestinationRequest, isTesting: Bool) throws(DestinationResolutionError) -> ResolvedDestination? {
        let platform = request.platform
        switch platform.kind {
        case .mac:
            let specifier = DestinationSpecifier.macOS(architecture: request.architecture)
            return ResolvedDestination(specifier: specifier, displayName: describe("macOS", architecture: request.architecture))
        case .macCatalyst:
            let specifier = DestinationSpecifier.macOS(architecture: request.architecture, variant: "Mac Catalyst")
            return ResolvedDestination(specifier: specifier, displayName: describe("Mac Catalyst", architecture: request.architecture))
        case .device:
            guard let device = request.device else {
                if isTesting {
                    throw .deviceRequiredForTesting(platform)
                }
                return ResolvedDestination(specifier: .generic(platform.destinationPlatform), displayName: "any \(platform.destinationPlatform) device")
            }
            if looksLikeIdentifier(device) {
                return ResolvedDestination(specifier: .device(identifier: device), displayName: device)
            }
            let specifier = DestinationSpecifier.device(platform.destinationPlatform, name: device, architecture: request.architecture)
            return ResolvedDestination(specifier: specifier, displayName: device)
        case .simulator:
            guard let simulator = request.simulator else {
                return nil
            }
            if looksLikeIdentifier(simulator) {
                return ResolvedDestination(specifier: .device(identifier: simulator), displayName: simulator)
            }
            let specifier = DestinationSpecifier.simulator(
                platform.destinationPlatform,
                name: simulator,
                operatingSystemVersion: request.operatingSystemVersion,
                architecture: request.architecture
            )
            var displayName = simulator
            if let operatingSystemVersion = request.operatingSystemVersion {
                displayName += " (\(platform.destinationPlatform) \(operatingSystemVersion))"
            }
            return ResolvedDestination(specifier: specifier, displayName: displayName)
        }
    }

    /// The simulator to use when the command line names none: the newest OS
    /// version first, iPhones before other devices of the same version, and
    /// otherwise the order xcodebuild lists them in.
    package static func automaticSimulator(for request: DestinationRequest, from destinations: DestinationList) throws(DestinationResolutionError) -> ResolvedDestination {
        let platformName = request.platform.destinationPlatformName
        let candidates = destinations.compatible.enumerated().filter { _, destination in
            destination.platform == platformName
                && !destination.isGeneric
                && destination.error == nil
                && (request.operatingSystemVersion == nil || destination.operatingSystemVersion == request.operatingSystemVersion)
        }
        let ordered = candidates.sorted { left, right in
            let leftVersion = DottedVersionNumber(left.element.operatingSystemVersion)
            let rightVersion = DottedVersionNumber(right.element.operatingSystemVersion)
            if leftVersion != rightVersion {
                return leftVersion > rightVersion
            }
            let leftIsPhone = left.element.name?.hasPrefix("iPhone") == true
            let rightIsPhone = right.element.name?.hasPrefix("iPhone") == true
            if leftIsPhone != rightIsPhone {
                return leftIsPhone
            }
            return left.offset < right.offset
        }
        guard let chosen = ordered.first?.element, let identifier = chosen.identifier else {
            throw .noAvailableSimulator(
                platformName: platformName,
                operatingSystemVersion: request.operatingSystemVersion,
                availableDestinations: destinations.compatible.map(\.specifier.rawValue)
            )
        }
        var displayName = chosen.name ?? identifier
        if let version = chosen.operatingSystemVersion {
            displayName += " (\(request.platform.destinationPlatform) \(version))"
        }
        return ResolvedDestination(specifier: .device(identifier: identifier), displayName: displayName, wasChosenAutomatically: true)
    }

    /// Whether a `--simulator` or `--device` value is a UDID rather than a name.
    static func looksLikeIdentifier(_ value: String) -> Bool {
        value.count >= 25 && value.allSatisfy { $0 == "-" || $0.isHexDigit }
    }

    private static func describe(_ name: String, architecture: String?) -> String {
        guard let architecture else {
            return name
        }
        return "\(name) (\(architecture))"
    }
}

/// An OS version that compares component by component, so that 27.10 is newer than 27.9.
struct DottedVersionNumber: Comparable {
    var components: [Int]

    init(_ text: String?) {
        components = (text ?? "").split(separator: ".").map { Int($0) ?? 0 }
    }

    static func < (left: DottedVersionNumber, right: DottedVersionNumber) -> Bool {
        let count = max(left.components.count, right.components.count)
        for index in 0..<count {
            let leftComponent = index < left.components.count ? left.components[index] : 0
            let rightComponent = index < right.components.count ? right.components[index] : 0
            if leftComponent != rightComponent {
                return leftComponent < rightComponent
            }
        }
        return false
    }

    static func == (left: DottedVersionNumber, right: DottedVersionNumber) -> Bool {
        !(left < right) && !(right < left)
    }
}
