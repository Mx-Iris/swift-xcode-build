import Foundation
package import System

/// Finds the xcodebuild to run.
package enum ExecutableLocator {
    /// The fallback when `PATH` has no xcodebuild.
    package static let defaultXcodebuildPath: FilePath = "/usr/bin/xcodebuild"

    /// The first executable `xcodebuild` in the absolute directories of a
    /// `PATH`, or `/usr/bin/xcodebuild`.
    ///
    /// Looking it up in `PATH`, as a shell would, lets a wrapper earlier in
    /// `PATH` stand in for it — the xcodebuild shim of a build slot, for one.
    package static func xcodebuildPath(searchPath: String?) -> FilePath {
        for directory in (searchPath ?? "").split(separator: ":") where directory.hasPrefix("/") {
            let candidate = FilePath(String(directory)).appending("xcodebuild")
            if FileManager.default.isExecutableFile(atPath: candidate.string) {
                return candidate
            }
        }
        return defaultXcodebuildPath
    }
}
