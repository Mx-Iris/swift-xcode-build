import Foundation
package import System
import Subprocess

/// An error or warning that a result bundle records.
package struct ResultIssue: Decodable, Sendable, Hashable {
    /// The kind of issue, such as `Swift Compiler Error`.
    package var issueType: String?

    package var message: String

    package var targetName: String?

    /// Where the issue is: a file URL whose fragment holds zero-based line
    /// and column numbers, such as
    /// `file:///App/View.swift#…&StartingColumnNumber=4&StartingLineNumber=41…`.
    package var sourceURL: String?

    package init(issueType: String? = nil, message: String, targetName: String? = nil, sourceURL: String? = nil) {
        self.issueType = issueType
        self.message = message
        self.targetName = targetName
        self.sourceURL = sourceURL
    }
}

/// What `xcresulttool get build-results` reports.
package struct BuildResults: Decodable, Sendable, Hashable {
    /// Such as `succeeded`, `failed`, or `notRequested`.
    package var status: String?
    package var errorCount: Int
    package var warningCount: Int
    package var analyzerWarningCount: Int
    package var errors: [ResultIssue]
    package var warnings: [ResultIssue]
    package var analyzerWarnings: [ResultIssue]

    private enum CodingKeys: String, CodingKey {
        case status
        case errorCount
        case warningCount
        case analyzerWarningCount
        case errors
        case warnings
        case analyzerWarnings
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        errors = try container.decodeIfPresent([ResultIssue].self, forKey: .errors) ?? []
        warnings = try container.decodeIfPresent([ResultIssue].self, forKey: .warnings) ?? []
        analyzerWarnings = try container.decodeIfPresent([ResultIssue].self, forKey: .analyzerWarnings) ?? []
        errorCount = try container.decodeIfPresent(Int.self, forKey: .errorCount) ?? errors.count
        warningCount = try container.decodeIfPresent(Int.self, forKey: .warningCount) ?? warnings.count
        analyzerWarningCount = try container.decodeIfPresent(Int.self, forKey: .analyzerWarningCount) ?? analyzerWarnings.count
    }
}

/// A failed test that a result bundle records.
package struct TestFailure: Decodable, Sendable, Hashable {
    /// The test function, such as `testFailsToo()`.
    package var testName: String

    package var targetName: String?

    /// The test within its target, such as `LegacyTests/testFailsToo()`.
    package var testIdentifierString: String?

    /// What went wrong; may span several lines.
    package var failureText: String

    /// Where the failing expectation or assertion is, when the result bundle's test tree says.
    package var location: SourceLocation?

    private enum CodingKeys: String, CodingKey {
        case testName
        case targetName
        case testIdentifierString
        case failureText
    }

    package init(
        testName: String,
        targetName: String? = nil,
        testIdentifierString: String? = nil,
        failureText: String,
        location: SourceLocation? = nil
    ) {
        self.testName = testName
        self.targetName = targetName
        self.testIdentifierString = testIdentifierString
        self.failureText = failureText
        self.location = location
    }

    /// The test as `-only-testing` names it: `Target/Class/test()` or `Target/test()`.
    package var identifier: String {
        let test = testIdentifierString ?? testName
        guard let targetName else {
            return test
        }
        return targetName + "/" + test
    }
}

/// What `xcresulttool get test-results summary` reports.
package struct TestSummary: Decodable, Sendable, Hashable {
    /// Such as `Passed` or `Failed`.
    package var result: String?
    package var totalTestCount: Int
    package var passedTests: Int
    package var failedTests: Int
    package var skippedTests: Int
    package var expectedFailures: Int
    package var testFailures: [TestFailure]

    private enum CodingKeys: String, CodingKey {
        case result
        case totalTestCount
        case passedTests
        case failedTests
        case skippedTests
        case expectedFailures
        case testFailures
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = try container.decodeIfPresent(String.self, forKey: .result)
        passedTests = try container.decodeIfPresent(Int.self, forKey: .passedTests) ?? 0
        failedTests = try container.decodeIfPresent(Int.self, forKey: .failedTests) ?? 0
        skippedTests = try container.decodeIfPresent(Int.self, forKey: .skippedTests) ?? 0
        expectedFailures = try container.decodeIfPresent(Int.self, forKey: .expectedFailures) ?? 0
        totalTestCount = try container.decodeIfPresent(Int.self, forKey: .totalTestCount)
            ?? passedTests + failedTests + skippedTests + expectedFailures
        testFailures = try container.decodeIfPresent([TestFailure].self, forKey: .testFailures) ?? []
    }
}

/// What `xcresulttool get test-results tests` reports: the tree of test
/// plans, bundles, suites, cases, and failure messages.
package struct TestTree: Decodable, Sendable, Hashable {
    package var testNodes: [TestNode]

    private enum CodingKeys: String, CodingKey {
        case testNodes
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        testNodes = try container.decodeIfPresent([TestNode].self, forKey: .testNodes) ?? []
    }

    /// The failures with the location of each, matched to the test tree by
    /// target, test, and order: the n-th failure of a test in the summary is
    /// the n-th failure message under that test in the tree.
    ///
    /// Xcode 27 gives a failure message a `sourceLocation`; Xcode 26 writes
    /// `File.swift:6: ` in front of its text instead, with no directory.
    package func locating(_ failures: [TestFailure]) -> [TestFailure] {
        var locationsByTest: [String: [SourceLocation?]] = [:]
        func visit(_ node: TestNode, targetName: String?) {
            var targetName = targetName
            if node.nodeType?.hasSuffix("test bundle") == true {
                targetName = node.name
            }
            if node.nodeType == "Test Case", let identifier = node.nodeIdentifier {
                locationsByTest[Self.key(targetName: targetName, test: identifier), default: []] += node.failureMessageLocations()
                return
            }
            for child in node.children {
                visit(child, targetName: targetName)
            }
        }
        for node in testNodes {
            visit(node, targetName: nil)
        }
        return failures.map { failure in
            var failure = failure
            let key = Self.key(targetName: failure.targetName, test: failure.testIdentifierString ?? failure.testName)
            if var locations = locationsByTest[key], !locations.isEmpty {
                failure.location = locations.removeFirst()
                locationsByTest[key] = locations
            }
            return failure
        }
    }

    private static func key(targetName: String?, test: String) -> String {
        (targetName ?? "") + "/" + test
    }
}

/// A node of the test tree.
package struct TestNode: Decodable, Sendable, Hashable {
    /// Such as `Test Plan`, `Unit test bundle`, `Test Suite`, `Test Case`, `Failure Message`.
    package var nodeType: String?

    /// For a test case, the test as the summary identifies it, such as `LegacyTests/testFailsToo()`.
    package var nodeIdentifier: String?

    package var name: String
    package var sourceLocation: NodeSourceLocation?
    package var children: [TestNode]

    /// A file and a one-based line.
    package struct NodeSourceLocation: Decodable, Sendable, Hashable {
        package var filePath: String
        package var lineNumber: Int
    }

    private enum CodingKeys: String, CodingKey {
        case nodeType
        case nodeIdentifier
        case name
        case sourceLocation
        case children
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nodeType = try container.decodeIfPresent(String.self, forKey: .nodeType)
        nodeIdentifier = try container.decodeIfPresent(String.self, forKey: .nodeIdentifier)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        sourceLocation = try container.decodeIfPresent(NodeSourceLocation.self, forKey: .sourceLocation)
        children = try container.decodeIfPresent([TestNode].self, forKey: .children) ?? []
    }

    /// The location of each failure message under this node, in order.
    func failureMessageLocations() -> [SourceLocation?] {
        if nodeType == "Failure Message" {
            if let sourceLocation {
                return [SourceLocation(path: FilePath(sourceLocation.filePath), line: sourceLocation.lineNumber)]
            }
            return [Self.locationPrefix(of: name)]
        }
        return children.flatMap { $0.failureMessageLocations() }
    }

    /// `FailingTests.swift:6` from a message such as `FailingTests.swift:6: Expectation failed: …`.
    static func locationPrefix(of message: String) -> SourceLocation? {
        let parts = message.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let line = Int(parts[1]), parts[2].hasPrefix(" "),
            !parts[0].isEmpty, parts[0].contains("."), !parts[0].contains(" ")
        else {
            return nil
        }
        return SourceLocation(path: FilePath(String(parts[0])), line: line)
    }
}

extension ResultBundleReader {
    /// Adds where the build spent its time to a report, from its result
    /// bundle's build log, or a note that it can't. The critical path comes
    /// from the target graph of the build description the run's log names.
    package func addTiming(to report: inout ActionReport) async {
        guard let resultBundlePath = report.resultBundlePath, FileManager.default.fileExists(atPath: resultBundlePath.string) else {
            report.notices.append("no timing: the run has no result bundle")
            return
        }
        let log: BuildLog
        do {
            log = try await buildLog(at: resultBundlePath)
        } catch {
            report.notices.append("no timing: the build log could not be read: \(error)")
            return
        }
        var targetGraph: TargetGraph?
        // A build that stopped before any target did work has no critical path to miss.
        if log.subsections.contains(where: { $0.targetName != nil }) {
            do {
                targetGraph = try Self.targetGraph(ofRunLog: report.logPath)
            } catch {
                report.notices.append("no critical path: \(error)")
            }
        }
        report.timing = BuildTiming(log: log, targetGraph: targetGraph)
    }

    /// The target graph of the build description a run's log names.
    private static func targetGraph(ofRunLog logPath: FilePath) throws(TargetGraphReadingError) -> TargetGraph {
        guard let description = try TargetGraph.buildDescriptionPath(inLog: logPath) else {
            throw TargetGraphReadingError("the run's log names no build description")
        }
        return try TargetGraph(contentsOf: description.appending(TargetGraph.fileName))
    }
}

/// Why a result bundle could not be read.
package struct ResultBundleReadingError: Error, Sendable, CustomStringConvertible {
    package var description: String

    package init(_ description: String) {
        self.description = description
    }
}

/// Reads a result bundle with `xcrun xcresulttool`, so the Xcode that
/// `DEVELOPER_DIR` or `xcode-select` picks reads it.
package struct ResultBundleReader: Sendable {
    package var xcrunPath: FilePath

    package init(xcrunPath: FilePath = "/usr/bin/xcrun") {
        self.xcrunPath = xcrunPath
    }

    package func buildResults(at bundle: FilePath) async throws -> BuildResults {
        try await decode(BuildResults.self, arguments: ["xcresulttool", "get", "build-results", "--path", bundle.string, "--compact"])
    }

    package func testSummary(at bundle: FilePath) async throws -> TestSummary {
        try await decode(TestSummary.self, arguments: ["xcresulttool", "get", "test-results", "summary", "--path", bundle.string, "--compact"])
    }

    package func buildLog(at bundle: FilePath) async throws -> BuildLog {
        try await decode(BuildLog.self, arguments: ["xcresulttool", "get", "log", "--path", bundle.string, "--type", "build", "--compact"])
    }

    package func testTree(at bundle: FilePath) async throws -> TestTree {
        try await decode(TestTree.self, arguments: ["xcresulttool", "get", "test-results", "tests", "--path", bundle.string, "--compact"])
    }

    private func decode<Value: Decodable>(_ type: Value.Type, arguments: [String]) async throws -> Value {
        let result = try await Subprocess.run(
            .path(xcrunPath),
            arguments: Arguments(arguments),
            output: .bytes(limit: 256 * 1024 * 1024),
            error: .string(limit: 64 * 1024)
        )
        guard result.terminationStatus.isSuccess else {
            let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ResultBundleReadingError("xcresulttool \(arguments.dropFirst().prefix(2).joined(separator: " ")) failed (\(result.terminationStatus)): \(message)")
        }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(result.standardOutput))
        } catch {
            throw ResultBundleReadingError("xcresulttool printed JSON that could not be read: \(error)")
        }
    }
}
