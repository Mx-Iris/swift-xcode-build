import Foundation
package import System
package import XcodeBuild

/// Settings for the tests that run the real xcodebuild.
///
/// - `SWIFT_XCODE_BUILD_TESTS_SKIP_REAL=1` skips them.
/// - `SWIFT_XCODE_BUILD_TESTS_DERIVED_DATA` is the directory for their
///   derived data. Without it they use a directory in the temporary directory,
///   never Xcode's own derived data.
/// - `SWIFT_XCODE_BUILD_TESTS_BUILD=1` also runs the tests that build, which
///   take longer.
///
/// The tests run `/usr/bin/xcodebuild`, so `DEVELOPER_DIR` selects the Xcode they test against.
package enum RealXcodeBuild {
    package static let environment = ProcessInfo.processInfo.environment

    package static var isEnabled: Bool {
        environment["SWIFT_XCODE_BUILD_TESTS_SKIP_REAL"] != "1"
            && FileManager.default.isExecutableFile(atPath: "/usr/bin/xcodebuild")
    }

    package static var buildsAreEnabled: Bool {
        isEnabled && environment["SWIFT_XCODE_BUILD_TESTS_BUILD"] == "1"
    }

    package static let derivedData: FilePath = {
        if let path = environment["SWIFT_XCODE_BUILD_TESTS_DERIVED_DATA"], !path.isEmpty {
            return FilePath(path)
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "swift-xcode-build-tests-derived-data")
        return FilePath(directory.path(percentEncoded: false))
    }()

    /// A tool that runs the real xcodebuild in a directory.
    package static func tool(in workingDirectory: FilePath? = nil) -> XcodeBuildTool {
        XcodeBuildTool(workingDirectory: workingDirectory)
    }

    package static let minimalProjectFile = Fixtures.minimalProject.appending("MinimalProject.xcodeproj")
}
