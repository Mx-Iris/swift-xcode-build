package import Foundation
package import System

/// Where one run keeps its result bundle, its log, and its report.
package struct RunArtifacts: Sendable, Hashable {
    /// The run's name, such as `test-20261130T021500Z`.
    package var name: String

    /// The result bundle xcodebuild writes (`-resultBundlePath`).
    package var resultBundlePath: FilePath

    /// The file the run's whole log goes to.
    package var logPath: FilePath

    /// The run's full report as JSON, saved when the run ends.
    package var reportPath: FilePath

    /// The files of the run called `name` in a directory.
    package init(directory: FilePath, name: String) {
        self.name = name
        resultBundlePath = directory.appending(name + ".xcresult")
        logPath = directory.appending(name + ".log")
        reportPath = directory.appending(name + ".json")
    }
}

/// Why a run named on the command line can't be found.
package enum RunReferenceError: Error, Hashable, CustomStringConvertible {
    case noRuns(directory: String)
    case unknownRun(reference: String, availableRuns: [String])
    case tooFewRuns(reference: String, runCount: Int)
    case noSavedReport(run: String)
    case noEarlierRun(run: String)

    package var description: String {
        switch self {
        case .noRuns(let directory):
            "no runs in \(directory); pass the --derived-data-path the runs used"
        case .unknownRun(let reference, let availableRuns):
            "no run \"\(reference)\"; the runs are: \(availableRuns.joined(separator: ", "))"
        case .tooFewRuns(let reference, let runCount):
            "no run \"\(reference)\"; there are only \(runCount)"
        case .noSavedReport(let run):
            "the run \(run) has no saved report; it may not have finished"
        case .noEarlierRun(let run):
            "no run before \(run) of the same action and scheme to compare it with; name the older run"
        }
    }
}

/// The directory that keeps the result bundles and logs of the last runs:
/// `<derived data>/Logs/swift-xcode-build`, or `swift-xcode-build` in the
/// temporary directory without derived data path.
package struct RunArtifactsLocation: Sendable, Hashable {
    /// How many runs the directory keeps, counting the one being allocated.
    package static let keptRunCount = 10

    package var directory: FilePath

    package init(derivedDataPath: FilePath?, temporaryDirectory: FilePath) {
        if let derivedDataPath {
            directory = derivedDataPath.appending("Logs").appending("swift-xcode-build")
        } else {
            directory = temporaryDirectory.appending("swift-xcode-build")
        }
    }

    /// Creates the directory if needed, removes all but the newest runs, and
    /// picks names for a new run of an action, such as `test-20261130T021500Z`.
    ///
    /// Two runs in the same second get `-2`, `-3`, … after the time.
    package func allocate(action: String, at date: Date) throws -> RunArtifacts {
        try FileManager.default.createDirectory(atPath: directory.string, withIntermediateDirectories: true)
        try pruneRuns(keeping: Self.keptRunCount - 1)
        let timestamp = Self.timestamp(for: date)
        var sequenceNumber = 1
        while true {
            let name = sequenceNumber == 1 ? "\(action)-\(timestamp)" : "\(action)-\(timestamp)-\(sequenceNumber)"
            let artifacts = RunArtifacts(directory: directory, name: name)
            let fileManager = FileManager.default
            let paths = [artifacts.resultBundlePath, artifacts.logPath, artifacts.reportPath]
            if !paths.contains(where: { fileManager.fileExists(atPath: $0.string) }) {
                return artifacts
            }
            sequenceNumber += 1
        }
    }

    /// The runs in the directory, oldest first.
    package func runs() throws -> [RunArtifacts] {
        guard FileManager.default.fileExists(atPath: directory.string) else {
            return []
        }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.string).compactMap(RunName.init(fileName:)))
        return names.sorted().map { RunArtifacts(directory: directory, name: $0.fileBaseName) }
    }

    /// The run a command line names: `latest`, `latest~N` for the N-th run
    /// before it, a run's name such as `test-20261130T021500Z`, or the path
    /// of any of a run's files, which may be in another directory.
    package func resolve(_ reference: String) throws -> RunArtifacts {
        if reference.contains("/") || RunName.extensions.contains(where: { reference.hasSuffix($0) }) {
            let path = FilePath(reference)
            guard let fileName = path.lastComponent?.string, let runName = RunName(fileName: fileName) else {
                throw RunReferenceError.unknownRun(reference: reference, availableRuns: [])
            }
            return RunArtifacts(directory: path.removingLastComponent(), name: runName.fileBaseName)
        }
        let runs = try runs()
        guard !runs.isEmpty else {
            throw RunReferenceError.noRuns(directory: directory.string)
        }
        if reference == "latest" || reference.hasPrefix("latest~") {
            let stepsBack = reference == "latest" ? 0 : Int(reference.dropFirst("latest~".count))
            guard let stepsBack, stepsBack >= 0 else {
                throw RunReferenceError.unknownRun(reference: reference, availableRuns: runs.map(\.name))
            }
            guard stepsBack < runs.count else {
                throw RunReferenceError.tooFewRuns(reference: reference, runCount: runs.count)
            }
            return runs[runs.count - 1 - stepsBack]
        }
        guard let run = runs.first(where: { $0.name == reference }) else {
            throw RunReferenceError.unknownRun(reference: reference, availableRuns: runs.map(\.name))
        }
        return run
    }

    /// Removes the result bundles and logs of all but the newest runs. Other files stay.
    func pruneRuns(keeping keptCount: Int) throws {
        let fileManager = FileManager.default
        let entries = try fileManager.contentsOfDirectory(atPath: directory.string)
        var entriesByRun: [RunName: [String]] = [:]
        for entry in entries {
            if let runName = RunName(fileName: entry) {
                entriesByRun[runName, default: []].append(entry)
            }
        }
        let runsToRemove = entriesByRun.keys.sorted(by: >).dropFirst(max(keptCount, 0))
        for runName in runsToRemove {
            for entry in entriesByRun[runName] ?? [] {
                try fileManager.removeItem(atPath: directory.appending(entry).string)
            }
        }
    }

    /// The UTC time of a run, as `yyyyMMdd'T'HHmmss'Z'`.
    static func timestamp(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func padded(_ value: Int?, _ width: Int) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(width - text.count, 0)) + text
        }
        return padded(components.year, 4) + padded(components.month, 2) + padded(components.day, 2) + "T"
            + padded(components.hour, 2) + padded(components.minute, 2) + padded(components.second, 2) + "Z"
    }
}

/// The name a run gives its result bundle and its log, without the extension,
/// ordered by when the run started.
struct RunName: Hashable, Comparable {
    static let actions = ["build", "build-for-testing", "test", "test-without-building"]
    static let extensions = [".xcresult", ".log", ".json"]

    var action: String
    var timestamp: String
    var sequenceNumber: Int

    /// The run a file in the directory belongs to, or `nil` for any other file.
    init?(fileName: String) {
        guard let fileExtension = Self.extensions.first(where: { fileName.hasSuffix($0) }) else {
            return nil
        }
        let baseName = String(fileName.dropLast(fileExtension.count))
        // The longest action first, so that "build-for-testing-…" is not read as "build" plus "for-testing-…".
        for action in Self.actions.sorted(by: { $0.count > $1.count }) where baseName.hasPrefix(action + "-") {
            let rest = baseName.dropFirst(action.count + 1)
            let parts = rest.split(separator: "-", omittingEmptySubsequences: false)
            guard let timestamp = parts.first, Self.isTimestamp(timestamp) else {
                return nil
            }
            switch parts.count {
            case 1:
                sequenceNumber = 1
            case 2:
                guard let number = Int(parts[1]), number >= 2 else {
                    return nil
                }
                sequenceNumber = number
            default:
                return nil
            }
            self.action = action
            self.timestamp = String(timestamp)
            return
        }
        return nil
    }

    /// The name the run's files share, without an extension.
    var fileBaseName: String {
        sequenceNumber == 1 ? "\(action)-\(timestamp)" : "\(action)-\(timestamp)-\(sequenceNumber)"
    }

    static func < (left: RunName, right: RunName) -> Bool {
        (left.timestamp, left.sequenceNumber, left.action) < (right.timestamp, right.sequenceNumber, right.action)
    }

    private static func isTimestamp(_ text: Substring) -> Bool {
        let characters = Array(text)
        guard characters.count == 16, characters[8] == "T", characters[15] == "Z" else {
            return false
        }
        return characters[0..<8].allSatisfy(\.isNumber) && characters[9..<15].allSatisfy(\.isNumber)
    }
}
