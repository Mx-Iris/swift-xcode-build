import Foundation
package import System

/// A file and a one-based line and column, as a compiler prints them.
package struct SourceLocation: Sendable, Hashable {
    package var path: FilePath
    package var line: Int?
    package var column: Int?

    package init(path: FilePath, line: Int? = nil, column: Int? = nil) {
        self.path = path
        self.line = line
        self.column = column
    }

    /// The location in a result bundle's `sourceURL`.
    ///
    /// The URL's fragment counts lines and columns from zero
    /// (`StartingLineNumber=2&StartingColumnNumber=4` for what the compiler
    /// prints as `3:5`); the location counts them from one.
    package init?(sourceURL: String) {
        guard let url = URL(string: sourceURL), url.isFileURL else {
            return nil
        }
        path = FilePath(url.path(percentEncoded: false))
        var numbers: [String: Int] = [:]
        for pair in (url.fragment(percentEncoded: false) ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2, let value = Int(parts[1]) {
                numbers[String(parts[0])] = value
            }
        }
        line = numbers["StartingLineNumber"].map { $0 + 1 }
        column = numbers["StartingColumnNumber"].map { $0 + 1 }
    }

    /// `path:line:column`, with the path relative to the working directory when it's inside it.
    package func displayText(relativeTo workingDirectory: FilePath?) -> String {
        var text = Self.displayPath(path, relativeTo: workingDirectory)
        if let line {
            text += ":\(line)"
            if let column {
                text += ":\(column)"
            }
        }
        return text
    }

    /// A path relative to the working directory when it's inside it, either
    /// as written or with symbolic links resolved (`/tmp` is `/private/tmp`).
    package static func displayPath(_ path: FilePath, relativeTo workingDirectory: FilePath?) -> String {
        guard let workingDirectory else {
            return path.string
        }
        let resolvedWorkingDirectory = FilePath(URL(filePath: workingDirectory.string).resolvingSymlinksInPath().path(percentEncoded: false))
        let resolvedPath = FilePath(URL(filePath: path.string).resolvingSymlinksInPath().path(percentEncoded: false))
        for (directory, candidate) in [(workingDirectory, path), (resolvedWorkingDirectory, resolvedPath)] {
            var relative = candidate
            if !directory.isEmpty, directory != candidate, relative.removePrefix(directory) {
                return relative.string
            }
        }
        return path.string
    }
}
