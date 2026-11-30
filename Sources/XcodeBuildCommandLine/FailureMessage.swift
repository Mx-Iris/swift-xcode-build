import Foundation
import XcodeBuild

/// What the command prints when an error stops it.
package enum FailureMessage {
    /// xcodebuild's own `error:` lines when its output has any, such as
    /// `xcodebuild: error: The directory … does not contain an Xcode project`;
    /// otherwise the whole error, after `error: `.
    ///
    /// The whole error of a failed xcodebuild query also holds its command
    /// line and the lines it logs about writing a result bundle, which bury
    /// the one line that says what went wrong.
    package static func text(for error: any Error) -> String {
        if let error = error as? XcodeBuildError {
            let errorLines = error.outputTail
                .filter { $0.contains("error:") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if !errorLines.isEmpty {
                return errorLines.joined(separator: "\n")
            }
        }
        return "error: \(error)"
    }
}
