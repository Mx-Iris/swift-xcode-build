import Foundation
import System
import Testing
import TestingSupport
import XcodeBuild
import XcodeBuildCommandLine

struct `Choosing the destination` {
    @Test(arguments: [
        (DestinationRequest(), "platform=macOS"),
        (DestinationRequest(architecture: "x86_64"), "platform=macOS,arch=x86_64"),
        (DestinationRequest(platform: .macCatalyst), "platform=macOS,variant=Mac Catalyst"),
        (DestinationRequest(platform: .iOS), "generic/platform=iOS"),
        (DestinationRequest(platform: .visionOS), "generic/platform=visionOS"),
        (DestinationRequest(platform: .iOS, device: "Tester's iPhone"), "platform=iOS,name=Tester's iPhone"),
        (DestinationRequest(platform: .iOS, device: "00008150-000B0000000000BB"), "id=00008150-000B0000000000BB"),
        (DestinationRequest(platform: .iOSSimulator, simulator: "7F0E47DF-DEAB-4149-BD0A-3F52E9F02857"), "id=7F0E47DF-DEAB-4149-BD0A-3F52E9F02857"),
        (DestinationRequest(platform: .iOSSimulator, simulator: "iPhone 17 Pro"), "platform=iOS Simulator,name=iPhone 17 Pro"),
        (DestinationRequest(platform: .watchOSSimulator, simulator: "Apple Watch Ultra 3", operatingSystemVersion: "26.5"), "platform=watchOS Simulator,name=Apple Watch Ultra 3,OS=26.5"),
    ])
    func `the command line names the destination`(request: DestinationRequest, specifier: String) throws {
        let destination = try #require(try DestinationResolver.explicitDestination(for: request, isTesting: false))
        #expect(destination.specifier.rawValue == specifier)
        #expect(!destination.wasChosenAutomatically)
    }

    @Test func `testing on a device needs the device`() {
        #expect(throws: DestinationResolutionError.deviceRequiredForTesting(.iOS)) {
            try DestinationResolver.explicitDestination(for: DestinationRequest(platform: .iOS), isTesting: true)
        }
    }

    @Test func `a simulator platform without --simulator leaves the choice to the scheme's destinations`() throws {
        #expect(try DestinationResolver.explicitDestination(for: DestinationRequest(platform: .iOSSimulator), isTesting: false) == nil)
    }

    @Test(arguments: Fixtures.recordedXcodeVersions)
    func `without --simulator the newest OS wins, iPhones first`(xcodeVersion: String) throws {
        let destinations = try destinationList(recordedWith: xcodeVersion)

        let destination = try DestinationResolver.automaticSimulator(for: DestinationRequest(platform: .iOSSimulator), from: destinations)

        #expect(destination.specifier.rawValue == "id=08D5890A-2323-4549-89F5-25918CF65DAE")
        #expect(destination.displayName == "iPhone 17 (iOS 27.0)")
        #expect(destination.wasChosenAutomatically)
    }

    @Test func `--os narrows the automatic choice to that version`() throws {
        let destinations = try destinationList(recordedWith: "Xcode-27.2")

        let destination = try DestinationResolver.automaticSimulator(
            for: DestinationRequest(platform: .iOSSimulator, operatingSystemVersion: "18.5"),
            from: destinations
        )

        #expect(destination.displayName == "iPhone 16 (iOS 18.5)")
    }

    @Test func `of simulators with the same OS an iPhone is chosen over an iPad listed before it`() throws {
        let destinations = DestinationList(
            compatible: [
                simulator(id: "AAAAAAAA-0000-0000-0000-000000000001", version: "26.5", name: "iPad Pro 13-inch (M5)"),
                simulator(id: "AAAAAAAA-0000-0000-0000-000000000002", version: "27.0", name: "iPad (A16)"),
                simulator(id: "AAAAAAAA-0000-0000-0000-000000000003", version: "27.0", name: "iPhone Air"),
                simulator(id: "AAAAAAAA-0000-0000-0000-000000000004", version: "27.0", name: "iPhone 18 Pro"),
            ],
            incompatible: []
        )

        let destination = try DestinationResolver.automaticSimulator(for: DestinationRequest(platform: .iOSSimulator), from: destinations)

        #expect(destination.specifier.rawValue == "id=AAAAAAAA-0000-0000-0000-000000000003")
    }

    @Test func `OS versions compare by number, not by text`() throws {
        let destinations = DestinationList(
            compatible: [
                simulator(id: "AAAAAAAA-0000-0000-0000-000000000001", version: "27.9", name: "iPhone 17"),
                simulator(id: "AAAAAAAA-0000-0000-0000-000000000002", version: "27.10", name: "iPhone 17"),
            ],
            incompatible: []
        )

        let destination = try DestinationResolver.automaticSimulator(for: DestinationRequest(platform: .iOSSimulator), from: destinations)

        #expect(destination.specifier.rawValue == "id=AAAAAAAA-0000-0000-0000-000000000002")
    }

    @Test func `no simulator of the platform is an error that lists what there is`() throws {
        let destinations = try destinationList(recordedWith: "Xcode-27.2")

        let error = try #require(throws: DestinationResolutionError.self) {
            try DestinationResolver.automaticSimulator(for: DestinationRequest(platform: .tvOSSimulator), from: destinations)
        }

        guard case .noAvailableSimulator(let platformName, nil, let available) = error else {
            Issue.record("unexpected error \(error)")
            return
        }
        #expect(platformName == "tvOS Simulator")
        #expect(available.contains("platform=macOS,id=00006032-000C0000000000CC,arch=arm64"))
    }

    @Test func `the automatic choice asks xcodebuild for the scheme's destinations in the derived data path`() async throws {
        let recorded = Fixtures.outputPath("show-destinations.txt", recordedWith: "Xcode-27.2")
        let fake = try FakeXcodeBuild(#"printf '%s\n' "$@" > "$(dirname "$0")/arguments"; cat '\#(recorded.string)'"#)
        defer { fake.remove() }

        let destination = try await DestinationResolver(tool: fake.tool).resolve(
            DestinationRequest(platform: .iOSSimulator),
            isTesting: true,
            container: .workspace("App.xcworkspace"),
            scheme: "App",
            derivedDataPath: "/tmp/DerivedData"
        )

        #expect(destination.displayName == "iPhone 17 (iOS 27.0)")
        let arguments = try String(contentsOfFile: fake.path("arguments"), encoding: .utf8)
        #expect(arguments == "-showdestinations\n-workspace\nApp.xcworkspace\n-scheme\nApp\n-derivedDataPath\n/tmp/DerivedData\n")
    }

    private func destinationList(recordedWith xcodeVersion: String) throws -> DestinationList {
        let completion = try Fixtures.completion(standardOutput: "show-destinations.txt", recordedWith: xcodeVersion)
        return try ShowDestinationsCommand(scheme: "MinimalPackage").output(from: completion)
    }

    private func simulator(id: String, version: String, name: String) -> DestinationDescription {
        DestinationDescription(properties: [
            .init(key: "platform", value: "iOS Simulator"),
            .init(key: "arch", value: "arm64"),
            .init(key: "id", value: id),
            .init(key: "OS", value: version),
            .init(key: "name", value: name),
        ])
    }
}
