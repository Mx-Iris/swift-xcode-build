import Foundation
import System
import Testing
import TestingSupport
import XcodeBuild
import XcodeBuildCommandLine

struct `Listing schemes` {
    @Test func `a derived data path moves -list's derived data with a user default`() {
        let command = SchemeListing.command(container: .workspace("App.xcworkspace"), derivedDataPath: "/tmp/DerivedData")
        #expect(command.arguments == ["-list", "-json", "-workspace", "App.xcworkspace", "-IDECustomDerivedDataLocation=/tmp/DerivedData"])
    }

    @Test func `without a derived data path -list runs as it is`() {
        #expect(SchemeListing.command(container: .automatic, derivedDataPath: nil).arguments == ["-list", "-json"])
    }

    @Test(arguments: Fixtures.recordedXcodeVersions)
    func `a project lists its schemes, targets, and configurations`(xcodeVersion: String) async throws {
        let listing = try await listing("list-project.json", recordedWith: xcodeVersion)
        #expect(SchemeListing.text(listing) == """
            schemes:
              MinimalTool
            targets:
              MinimalTool
            configurations:
              Debug
              Release

            """)
    }

    @Test(arguments: Fixtures.recordedXcodeVersions)
    func `a workspace lists its schemes`(xcodeVersion: String) async throws {
        let listing = try await listing("list-package.json", recordedWith: xcodeVersion)
        #expect(SchemeListing.text(listing) == "schemes:\n  MinimalPackage\n")
    }

    @Test func `the JSON form names the kind of container`() async throws {
        let listing = try await listing("list-package.json", recordedWith: "Xcode-27.2")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(SchemeListing.json(listing).utf8)) as? [String: Any])
        #expect(object["kind"] as? String == "workspace")
        #expect(object["schemes"] as? [String] == ["MinimalPackage"])
    }

    private func listing(_ name: String, recordedWith xcodeVersion: String) async throws -> ListResult {
        let fake = try FakeXcodeBuild("cat '\(Fixtures.outputPath(name, recordedWith: xcodeVersion).string)'")
        defer { fake.remove() }
        return try await SchemeListing(tool: fake.tool).list(container: .automatic, derivedDataPath: nil)
    }
}

struct `Finding the app` {
    @Test func `the app is the target build directory and product name of each application target`() {
        let settings = [
            TargetBuildSettings(action: "build", target: "Framework", buildSettings: [
                "PRODUCT_TYPE": "com.apple.product-type.framework",
                "TARGET_BUILD_DIR": "/DerivedData/Build/Products/Debug-iphonesimulator",
                "FULL_PRODUCT_NAME": "Framework.framework",
            ]),
            TargetBuildSettings(action: "build", target: "App", buildSettings: [
                "PRODUCT_TYPE": "com.apple.product-type.application",
                "TARGET_BUILD_DIR": "/DerivedData/Build/Products/Debug-iphonesimulator",
                "FULL_PRODUCT_NAME": "App.app",
            ]),
            TargetBuildSettings(action: "build", target: "WatchApp", buildSettings: [
                "PRODUCT_TYPE": "com.apple.product-type.application.watchapp2-container",
                "TARGET_BUILD_DIR": "/DerivedData/Build/Products/Debug-watchsimulator",
                "FULL_PRODUCT_NAME": "WatchApp.app",
            ]),
        ]

        let applications = AppPathResolver.applications(in: settings)

        #expect(applications == [
            ApplicationProduct(target: "App", path: "/DerivedData/Build/Products/Debug-iphonesimulator/App.app"),
            ApplicationProduct(target: "WatchApp", path: "/DerivedData/Build/Products/Debug-watchsimulator/WatchApp.app"),
        ])
        #expect(AppPathResolver.text(applications) == """
            App: /DerivedData/Build/Products/Debug-iphonesimulator/App.app
            WatchApp: /DerivedData/Build/Products/Debug-watchsimulator/WatchApp.app

            """)
        #expect(AppPathResolver.text(Array(applications.prefix(1))) == "/DerivedData/Build/Products/Debug-iphonesimulator/App.app\n")
    }

    @Test func `the build settings are those of the scheme, configuration, destination, and derived data`() async throws {
        let fake = try FakeXcodeBuild(#"""
            printf '%s\n' "$@" > "$(dirname "$0")/arguments"
            echo '[{"action":"build","target":"App","buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.application","TARGET_BUILD_DIR":"/DerivedData/Build/Products/Release","FULL_PRODUCT_NAME":"App.app"}}]'
            """#)
        defer { fake.remove() }

        let applications = try await AppPathResolver(tool: fake.tool).applications(
            container: .project("App.xcodeproj"),
            scheme: "App",
            configuration: "Release",
            destination: .macOS(),
            derivedDataPath: "/DerivedData"
        )

        #expect(applications == [ApplicationProduct(target: "App", path: "/DerivedData/Build/Products/Release/App.app")])
        let arguments = try String(contentsOfFile: fake.path("arguments"), encoding: .utf8)
        #expect(arguments == "-showBuildSettings\n-json\n-project\nApp.xcodeproj\n-scheme\nApp\n-configuration\nRelease\n-destination\nplatform=macOS\n-derivedDataPath\n/DerivedData\n")
    }

    @Test func `a scheme without an app is an error that names its targets`() async throws {
        let fake = try FakeXcodeBuild(#"""
            echo '[{"action":"build","target":"Library","buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.library.static"}}]'
            """#)
        defer { fake.remove() }

        await #expect(throws: AppPathError.noApplicationTarget(scheme: "Library", targets: ["Library"])) {
            try await AppPathResolver(tool: fake.tool).applications(
                container: .automatic, scheme: "Library", configuration: nil, destination: .macOS(), derivedDataPath: nil
            )
        }
    }

    @Test(arguments: [
        (DestinationRequest(platform: .iOSSimulator), "generic/platform=iOS Simulator"),
        (DestinationRequest(platform: .watchOSSimulator), "generic/platform=watchOS Simulator"),
        (DestinationRequest(platform: .iOS), "generic/platform=iOS"),
        (DestinationRequest(platform: .iOSSimulator, simulator: "iPhone 17 Pro"), "platform=iOS Simulator,name=iPhone 17 Pro"),
        (DestinationRequest(), "platform=macOS"),
    ])
    func `app-path needs no particular simulator`(request: DestinationRequest, specifier: String) throws {
        #expect(try AppPathResolver.destination(for: request).specifier.rawValue == specifier)
    }
}
