package import Foundation
package import System
package import XcodeBuild

/// A shell script that stands in for xcodebuild, or for another developer
/// tool such as xcrun, in a temporary directory of its own.
package struct FakeXcodeBuild {
    package let directory: URL
    package let executablePath: FilePath

    /// Writes the script.
    ///
    /// - Parameters:
    ///   - script: The body of a `/bin/sh` script. It receives the
    ///     command's arguments as `$@`.
    ///   - executableName: The name of the script file.
    package init(_ script: String, named executableName: String = "xcodebuild") throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "swift-xcode-build-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appending(path: executableName)
        try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path(percentEncoded: false))
        executablePath = FilePath(executable.path(percentEncoded: false))
    }

    /// A tool that runs the script, with short grace periods so that
    /// cancellation tests finish quickly.
    package var tool: XcodeBuildTool {
        var tool = XcodeBuildTool(executablePath: executablePath)
        tool.cancellationGracePeriods = CancellationGracePeriods(interrupt: .milliseconds(500), terminate: .milliseconds(500))
        return tool
    }

    /// A path in the script's directory, for files the script writes.
    package func path(_ name: String) -> String {
        directory.appending(path: name).path(percentEncoded: false)
    }

    package func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// A query with any arguments whose result is the completion itself.
package struct RecordingQuery: XcodeBuildQueryCommand {
    package var arguments: [String]

    package init(arguments: [String]) {
        self.arguments = arguments
    }

    package func output(from completion: XcodeBuildCompletion) throws(XcodeBuildError) -> XcodeBuildCompletion {
        completion
    }
}

/// An action with any arguments whose result is the completion itself, including the last lines of its log.
package struct RecordingAction: XcodeBuildActionCommand {
    package var arguments: [String]

    package init(arguments: [String]) {
        self.arguments = arguments
    }

    package func output(from completion: XcodeBuildCompletion) throws(XcodeBuildError) -> XcodeBuildCompletion {
        completion
    }
}

/// An error a test's closure throws.
package struct ClosureFailure: Error, Equatable {
    package var message: String

    package init(message: String) {
        self.message = message
    }
}
