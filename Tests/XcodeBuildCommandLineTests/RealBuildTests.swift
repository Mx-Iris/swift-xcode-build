import Foundation
import System
import Testing
import TestingSupport
import XcodeBuild
import XcodeBuildCommandLine

/// Builds and tests a copy of the fixture package with the real xcodebuild
/// and xcresulttool. They run only with `SWIFT_XCODE_BUILD_TESTS_BUILD=1`;
/// `DEVELOPER_DIR` selects the Xcode.
@Suite(.enabled(if: RealXcodeBuild.buildsAreEnabled), .timeLimit(.minutes(10)))
struct `Real builds and tests` {
    @Test func `a compile error is reported where the compiler reports it, and the build exits with 65`() async throws {
        let package = try PackageCopy()
        defer { package.remove() }
        try package.write("func broken() {\n    let unused = 1\n    undefinedName()\n}\n", to: "Sources/MinimalLibrary/Broken.swift")

        let report = try await package.perform(.build(forTesting: false), derivedData: "command-line-compile-error")

        #expect(report.exitStatus == 65)
        let error = try #require(report.errors.first)
        #expect(error.message.localizedCaseInsensitiveContains("cannot find 'undefinedName' in scope"))
        #expect(error.location?.path.lastComponent?.string == "Broken.swift")
        #expect(error.location?.line == 3)
        #expect(error.location?.column == 5)
    }

    @Test func `failed swift-testing and XCTest tests are reported by name, and the run exits with 65`() async throws {
        let package = try PackageCopy()
        defer { package.remove() }
        try package.write("""
            import MinimalLibrary
            import Testing
            import XCTest

            @Test func failsOnPurpose() {
                #expect(greeting(for: "A") == "Hi")
            }

            final class LegacyTests: XCTestCase {
                func testFailsToo() {
                    XCTAssertEqual(1, 2)
                }
            }

            """, to: "Tests/MinimalLibraryTests/FailingTests.swift")

        let report = try await package.perform(.test(withoutBuilding: false), derivedData: "command-line-failing-tests")

        #expect(report.exitStatus == 65)
        #expect(report.tests?.passed == 1)
        #expect(report.tests?.failed == 2)
        #expect(Set(report.testFailures.map(\.identifier)) == ["MinimalLibraryTests/failsOnPurpose()", "MinimalLibraryTests/LegacyTests/testFailsToo()"])
    }

    @Test func `a simulator build without --simulator chooses one and builds for its architecture only`() async throws {
        let package = try PackageCopy()
        defer { package.remove() }

        let report = try await package.perform(
            .build(forTesting: false),
            destination: DestinationRequest(platform: .iOSSimulator),
            derivedData: "command-line-simulator"
        )

        #expect(report.succeeded)
        #expect(report.destination.wasChosenAutomatically)
        #expect(report.destination.specifier.rawValue.hasPrefix("id="))
        let log = try String(contentsOfFile: report.logPath.string, encoding: .utf8)
        #expect(!log.contains("x86_64-apple-ios"), "a concrete simulator builds only its own architecture")
    }

    @Test func `--timing finds the critical path through the build's own target graph`() async throws {
        let package = try PackageCopy()
        defer { package.remove() }

        let report = try await package.perform(.build(forTesting: false), derivedData: "command-line-timing", readsTiming: true)

        #expect(report.succeeded)
        #expect(report.notices.isEmpty, "\(report.notices)")
        let criticalPath = try #require(report.timing?.criticalPath)
        #expect(criticalPath.steps.last?.target.name.hasPrefix("MinimalLibrary") == true)
        #expect(criticalPath.steps.last?.target.projectName == "MinimalPackage")
    }
}

/// A copy of the fixture package in the temporary directory, for one test to change.
struct PackageCopy {
    let directory: TemporaryDirectory
    let path: FilePath

    init() throws {
        directory = try TemporaryDirectory()
        path = directory.path.appending("MinimalPackage")
        try FileManager.default.copyItem(atPath: Fixtures.minimalPackage.string, toPath: path.string)
    }

    func write(_ contents: String, to relativePath: String) throws {
        try contents.write(toFile: path.appending(relativePath).string, atomically: true, encoding: .utf8)
    }

    func perform(
        _ kind: ActionKind,
        destination: DestinationRequest = DestinationRequest(),
        derivedData: String,
        readsTiming: Bool = false
    ) async throws -> ActionReport {
        let runner = ActionRunner(tool: RealXcodeBuild.tool(in: path), temporaryDirectory: directory.path, readsTiming: readsTiming)
        let request = ActionRequest(
            kind: kind,
            scheme: "MinimalPackage",
            destination: destination,
            derivedDataPath: RealXcodeBuild.derivedData.appending(derivedData)
        )
        return try await runner.perform(request)
    }

    func remove() {
        directory.remove()
    }
}
