package import Foundation
package import System
package import XcodeBuild

/// Recorded tool output and the projects the real-xcodebuild tests work on.
package enum Fixtures {
    /// `Tests/Fixtures`.
    package static let directory = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Fixtures", directoryHint: .isDirectory)

    /// The Xcode versions whose output was recorded, as directory names under `Tests/Fixtures/Outputs`.
    package static let recordedXcodeVersions = ["Xcode-27.2", "Xcode-26.6"]

    /// The path of a recorded output file.
    package static func outputPath(_ name: String, recordedWith xcodeVersion: String) -> FilePath {
        FilePath(directory.appending(path: "Outputs/\(xcodeVersion)/\(name)").path(percentEncoded: false))
    }

    /// The bytes of a recorded output file.
    package static func output(_ name: String, recordedWith xcodeVersion: String) throws -> [UInt8] {
        let url = directory.appending(path: "Outputs/\(xcodeVersion)/\(name)")
        return Array(try Data(contentsOf: url))
    }

    /// A completion as if xcodebuild had printed a recorded file on standard output and exited with status 0.
    package static func completion(standardOutput name: String, recordedWith xcodeVersion: String) throws -> XcodeBuildCompletion {
        XcodeBuildCompletion(
            commandLine: ["/usr/bin/xcodebuild"],
            terminationStatus: .exited(0),
            standardOutput: try output(name, recordedWith: xcodeVersion)
        )
    }

    /// The Swift package with one library and one test target.
    package static let minimalPackage = FilePath(directory.appending(path: "MinimalPackage").path(percentEncoded: false))

    /// The Xcode project with one command-line tool target.
    package static let minimalProject = FilePath(directory.appending(path: "MinimalProject").path(percentEncoded: false))
}

extension XcodeBuildCompletion {
    /// A completion with only an exit status and output.
    package static func exited(_ status: Int32, standardOutput: String = "", standardError: String = "") -> XcodeBuildCompletion {
        XcodeBuildCompletion(
            commandLine: ["/usr/bin/xcodebuild"],
            terminationStatus: .exited(status),
            standardOutput: Array(standardOutput.utf8),
            standardError: Array(standardError.utf8)
        )
    }
}
