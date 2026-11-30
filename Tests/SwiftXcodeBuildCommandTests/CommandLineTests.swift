import ArgumentParser
import System
import Testing
import XcodeBuild
import XcodeBuildCommandLine
@testable import SwiftXcodeBuildCommand

/// The command line is the tool's contract: these pin the subcommands, the
/// options, and what they turn into.
struct `Command line` {
    @Test(arguments: [
        ("build", "BuildSubcommand"),
        ("test", "TestSubcommand"),
        ("schemes", "SchemesSubcommand"),
        ("app-path", "AppPathSubcommand"),
        ("report", "ReportSubcommand"),
        ("compare", "CompareSubcommand"),
    ])
    func `the root command has build, test, schemes, app-path, report, and compare`(name: String, typeName: String) throws {
        let arguments = ["schemes", "report", "compare"].contains(name) ? [name] : [name, "--scheme", "App"]
        let command = try SwiftXcodeBuild.parseAsRoot(arguments)
        #expect(String(describing: type(of: command)) == typeName)
    }

    @Test func `--version prints the version`() throws {
        let error = try #require(throws: (any Error).self) {
            try SwiftXcodeBuild.parseAsRoot(["--version"])
        }
        #expect(SwiftXcodeBuild.message(for: error) == "0.1.0")
    }

    @Test(arguments: [
        ["build", "--scheme", "App", "--workspace", "App.xcworkspace", "--project", "App.xcodeproj"],
        ["build", "--scheme", "App", "--platform", "android"],
        ["build", "--scheme", "App", "--simulator", "iPhone 17"],
        ["build", "--scheme", "App", "--platform", "ios-simulator", "--device", "My iPhone"],
        ["build", "--scheme", "App", "--os", "27.0"],
        ["build", "--scheme", "App", "--jobs", "0"],
        ["build", "--scheme", "App", "--output", "yaml"],
        ["test", "--scheme", "App", "--platform", "ios"],
        ["test", "--scheme", "App", "--parallel-testing-workers", "0"],
        ["build"],
    ])
    func `mistakes on the command line exit with status 64`(arguments: [String]) throws {
        let error = try #require(throws: (any Error).self) {
            try SwiftXcodeBuild.parseAsRoot(arguments)
        }
        #expect(SwiftXcodeBuild.exitCode(for: error) == .validationFailure)
    }

    @Test func `build options become a build request`() throws {
        let command = try #require(try SwiftXcodeBuild.parseAsRoot([
            "build", "--workspace", "App.xcworkspace", "--scheme", "App", "--configuration", "Release",
            "--platform", "ios-simulator", "--simulator", "iPhone 17 Pro", "--os", "27.0",
            "--derived-data-path", "/tmp/DerivedData", "--jobs", "8", "--for-testing",
            "--", "-quiet", "OTHER_SWIFT_FLAGS=-DCI",
        ]) as? BuildSubcommand)

        #expect(command.request == ActionRequest(
            kind: .build(forTesting: true),
            container: .workspace("App.xcworkspace"),
            scheme: "App",
            configuration: "Release",
            destination: DestinationRequest(platform: .iOSSimulator, simulator: "iPhone 17 Pro", operatingSystemVersion: "27.0"),
            derivedDataPath: "/tmp/DerivedData",
            jobCount: 8,
            additionalArguments: ["-quiet", "OTHER_SWIFT_FLAGS=-DCI"]
        ))
    }

    @Test func `test options become a test request`() throws {
        let command = try #require(try SwiftXcodeBuild.parseAsRoot([
            "test", "--project", "App.xcodeproj", "--scheme", "App",
            "--only-testing", "AppTests/LoginTests", "--only-testing", "AppTests/SignupTests",
            "--skip-testing", "AppTests/SlowTests", "--test-plan", "Unit",
            "--parallel-testing-workers", "4", "--without-building",
            "--platform", "ios", "--device", "Tester's iPhone",
        ]) as? TestSubcommand)

        #expect(command.request == ActionRequest(
            kind: .test(withoutBuilding: true),
            container: .project("App.xcodeproj"),
            scheme: "App",
            destination: DestinationRequest(platform: .iOS, device: "Tester's iPhone"),
            parallelTestingWorkerCount: 4,
            onlyTesting: ["AppTests/LoginTests", "AppTests/SignupTests"],
            skipTesting: ["AppTests/SlowTests"],
            testPlan: "Unit"
        ))
    }

    @Test func `without --platform a build is for macOS in the current directory`() throws {
        let command = try #require(try SwiftXcodeBuild.parseAsRoot(["build", "--scheme", "App"]) as? BuildSubcommand)
        #expect(command.request == ActionRequest(kind: .build(forTesting: false), scheme: "App"))
    }

    @Test func `report names the latest run, and compare the latest with the run before it, unless told otherwise`() throws {
        let report = try #require(try SwiftXcodeBuild.parseAsRoot(["report"]) as? ReportSubcommand)
        #expect(report.run == "latest")
        let compare = try #require(try SwiftXcodeBuild.parseAsRoot(["compare"]) as? CompareSubcommand)
        #expect(compare.older == nil)
        #expect(compare.newer == "latest")
        let named = try #require(try SwiftXcodeBuild.parseAsRoot([
            "compare", "build-20261130T020000Z", "latest~1", "--derived-data-path", "/DerivedData", "--timing", "--output", "json",
        ]) as? CompareSubcommand)
        #expect(named.older == "build-20261130T020000Z")
        #expect(named.newer == "latest~1")
        #expect(named.runLocation.location.directory == "/DerivedData/Logs/swift-xcode-build")
        #expect(named.readsTiming)
    }

    @Test func `build and test read --timing`() throws {
        let build = try #require(try SwiftXcodeBuild.parseAsRoot(["build", "--scheme", "App", "--timing"]) as? BuildSubcommand)
        #expect(build.action.readsTiming)
    }

    @Test func `--warnings, --verbose, and --output json are read`() throws {
        let command = try #require(try SwiftXcodeBuild.parseAsRoot([
            "test", "--scheme", "App", "--warnings", "--verbose", "--output", "json",
        ]) as? TestSubcommand)
        #expect(command.action.listsWarnings)
        #expect(command.action.echoesLog)
        #expect(command.action.report.output == .json)
    }
}
