package import XcodeBuild

/// The platform a build or a test runs for, as `--platform` names it.
package struct Platform: Sendable, Hashable, CustomStringConvertible {
    /// How xcodebuild reaches the run destinations of a platform.
    package enum Kind: Sendable, Hashable {
        /// The Mac itself.
        case mac

        /// The Mac, running an iPad app built with Mac Catalyst.
        case macCatalyst

        /// A physical device.
        case device

        /// A simulator.
        case simulator
    }

    /// The value of `--platform`, such as `ios-simulator`.
    package var name: String

    /// The operating system xcodebuild names the platform by, such as `iOS`.
    package var destinationPlatform: DestinationPlatform

    /// How xcodebuild reaches the platform's run destinations.
    package var kind: Kind

    package static let macOS = Platform(name: "macos", destinationPlatform: .macOS, kind: .mac)
    package static let macCatalyst = Platform(name: "mac-catalyst", destinationPlatform: .macOS, kind: .macCatalyst)
    package static let iOS = Platform(name: "ios", destinationPlatform: .iOS, kind: .device)
    package static let iOSSimulator = Platform(name: "ios-simulator", destinationPlatform: .iOS, kind: .simulator)
    package static let tvOS = Platform(name: "tvos", destinationPlatform: .tvOS, kind: .device)
    package static let tvOSSimulator = Platform(name: "tvos-simulator", destinationPlatform: .tvOS, kind: .simulator)
    package static let watchOS = Platform(name: "watchos", destinationPlatform: .watchOS, kind: .device)
    package static let watchOSSimulator = Platform(name: "watchos-simulator", destinationPlatform: .watchOS, kind: .simulator)
    package static let visionOS = Platform(name: "visionos", destinationPlatform: .visionOS, kind: .device)
    package static let visionOSSimulator = Platform(name: "visionos-simulator", destinationPlatform: .visionOS, kind: .simulator)

    /// Every platform, in the order the help lists them.
    package static let allCases: [Platform] = [
        .macOS, .macCatalyst,
        .iOS, .iOSSimulator,
        .tvOS, .tvOSSimulator,
        .watchOS, .watchOSSimulator,
        .visionOS, .visionOSSimulator,
    ]

    /// The platform `--platform` names, or `nil` for an unknown name.
    package init?(name: String) {
        guard let platform = Platform.allCases.first(where: { $0.name == name }) else {
            return nil
        }
        self = platform
    }

    private init(name: String, destinationPlatform: DestinationPlatform, kind: Kind) {
        self.name = name
        self.destinationPlatform = destinationPlatform
        self.kind = kind
    }

    /// The platform as xcodebuild's list of destinations writes it, such as `iOS Simulator`.
    package var destinationPlatformName: String {
        kind == .simulator ? destinationPlatform.rawValue + " Simulator" : destinationPlatform.rawValue
    }

    package var description: String {
        name
    }
}
