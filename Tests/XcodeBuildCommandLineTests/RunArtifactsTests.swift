import Foundation
import System
import Testing
import TestingSupport
import XcodeBuildCommandLine

struct `Where a run keeps its files` {
    @Test func `runs with a derived data path keep their files under its Logs directory`() throws {
        let location = RunArtifactsLocation(derivedDataPath: "/DerivedData/App", temporaryDirectory: "/tmp")
        #expect(location.directory == "/DerivedData/App/Logs/swift-xcode-build")
    }

    @Test func `runs without a derived data path keep their files in the temporary directory`() throws {
        let location = RunArtifactsLocation(derivedDataPath: nil, temporaryDirectory: "/private/var/folders/T")
        #expect(location.directory == "/private/var/folders/T/swift-xcode-build")
    }

    @Test func `a run's result bundle and log are named after its action and its UTC time`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")

        let artifacts = try location.allocate(action: "test", at: date("2026-11-30T02:15:00Z"))

        #expect(artifacts.resultBundlePath == directory.path.appending("Logs/swift-xcode-build/test-20261130T021500Z.xcresult"))
        #expect(artifacts.logPath == directory.path.appending("Logs/swift-xcode-build/test-20261130T021500Z.log"))
    }

    @Test func `two runs in the same second get different names`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")
        let first = try location.allocate(action: "build", at: date("2026-11-30T02:15:00Z"))
        try Data().write(to: URL(filePath: first.logPath.string))

        let second = try location.allocate(action: "build", at: date("2026-11-30T02:15:00Z"))

        #expect(second.logPath.lastComponent?.string == "build-20261130T021500Z-2.log")
        #expect(second.resultBundlePath.lastComponent?.string == "build-20261130T021500Z-2.xcresult")
    }

    @Test func `allocating a run keeps only the newest ten runs, counting the new one`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")
        try FileManager.default.createDirectory(atPath: location.directory.string, withIntermediateDirectories: true)
        // Twelve earlier runs, alternating actions, a minute apart: 00:01 … 00:12.
        for minute in 1...12 {
            let action = minute.isMultiple(of: 2) ? "test" : "build-for-testing"
            let baseName = "\(action)-20261130T00\(minute < 10 ? "0" : "")\(minute)00Z"
            try FileManager.default.createDirectory(atPath: location.directory.appending(baseName + ".xcresult").string, withIntermediateDirectories: true)
            try Data().write(to: URL(filePath: location.directory.appending(baseName + ".log").string))
        }

        _ = try location.allocate(action: "build", at: date("2026-11-30T01:00:00Z"))

        let remaining = try FileManager.default.contentsOfDirectory(atPath: location.directory.string).sorted()
        #expect(remaining.count == 18)
        #expect(remaining.first == "build-for-testing-20261130T000500Z.log")
        #expect(!remaining.contains("test-20261130T000200Z.log"))
        #expect(remaining.contains("test-20261130T000400Z.xcresult"))
    }

    @Test func `pruning leaves files that are not runs alone`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let location = RunArtifactsLocation(derivedDataPath: directory.path, temporaryDirectory: "/tmp")
        try FileManager.default.createDirectory(atPath: location.directory.string, withIntermediateDirectories: true)
        let others = ["notes.txt", "build-latest.log", "archive-20261130T000100Z.log", "test-2026-11-30.log"]
        for name in others {
            try Data().write(to: URL(filePath: location.directory.appending(name).string))
        }
        for minute in 10...25 {
            try Data().write(to: URL(filePath: location.directory.appending("test-20261130T00\(minute)00Z.log").string))
        }

        _ = try location.allocate(action: "test", at: date("2026-11-30T01:00:00Z"))

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: location.directory.string))
        #expect(remaining.isSuperset(of: others))
        #expect(remaining.count == others.count + 9)
    }

    private func date(_ text: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: text))
    }
}

struct `Finding xcodebuild` {
    @Test func `the first xcodebuild in PATH wins over /usr/bin/xcodebuild`() throws {
        let fake = try FakeXcodeBuild("exit 0")
        defer { fake.remove() }
        let directory = fake.executablePath.removingLastComponent()

        let path = ExecutableLocator.xcodebuildPath(searchPath: "/nonexistent:\(directory.string):/usr/bin")

        #expect(path == fake.executablePath)
    }

    @Test(arguments: [nil, "", "relative/bin:/nonexistent"])
    func `without an xcodebuild in PATH it is /usr/bin/xcodebuild`(searchPath: String?) {
        #expect(ExecutableLocator.xcodebuildPath(searchPath: searchPath) == "/usr/bin/xcodebuild")
    }
}

/// A directory of its own in the temporary directory, for one test.
struct TemporaryDirectory {
    let path: FilePath

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "swift-xcode-build-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = FilePath(url.path(percentEncoded: false))
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path.string)
    }
}
