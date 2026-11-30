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

    package init(testName: String, targetName: String? = nil, testIdentifierString: String? = nil, failureText: String) {
        self.testName = testName
        self.targetName = targetName
        self.testIdentifierString = testIdentifierString
        self.failureText = failureText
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
