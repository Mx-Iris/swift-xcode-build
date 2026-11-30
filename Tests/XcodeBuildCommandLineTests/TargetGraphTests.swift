import Foundation
import System
import Testing
import TestingSupport
import XcodeBuildCommandLine

struct `Target graph` {
    private static func target(_ name: String, in projectName: String = "MinimalPackage") -> TargetIdentity {
        TargetIdentity(name: name, projectName: projectName)
    }

    @Test func `a recorded target graph lists each target with its dependencies (Xcode 27.2)`() throws {
        let graph = try TargetGraph(contentsOf: Fixtures.outputPath("target-graph.txt", recordedWith: "Xcode-27.2"))

        #expect(graph.dependencies == [
            Self.target("MinimalLibrary-product"): [Self.target("MinimalLibrary")],
            Self.target("MinimalLibraryTests-product"): [Self.target("MinimalLibrary")],
            Self.target("MinimalLibrary"): [],
        ])
    }

    @Test func `a recorded target graph lists each target with its dependencies (Xcode 26.6), where a product target shares its library's name`() throws {
        let graph = try TargetGraph(contentsOf: Fixtures.outputPath("target-graph.txt", recordedWith: "Xcode-26.6"))

        #expect(graph.dependencies == [
            Self.target("MinimalLibrary"): [],
            Self.target("MinimalLibraryTests"): [Self.target("MinimalLibrary")],
        ])
    }

    @Test func `explicit, implicit, and transitive dependency lines all count as dependencies`() throws {
        let graph = try TargetGraph(contents: """
            Target dependency graph (5 targets)
            Target 'App' in project 'App'
            ➜ Explicit dependency on target 'Core' in project 'Package'
            ➜ Implicit dependency on target 'Linked' in project 'App' via file 'Linked.framework' in build phase 'Link Binary'
            ➜ Implicit dependency on target 'Flagged' in project 'App' via options '-framework Flagged' in build setting 'OTHER_LDFLAGS'
            ➜ Dependency on target 'Deep' in project 'App' via transitive dependency through 'Removed'
            Target 'Core' in project 'Package' (no dependencies)
            """)

        #expect(graph.dependencies[Self.target("App", in: "App")] == [
            Self.target("Core", in: "Package"),
            Self.target("Linked", in: "App"),
            Self.target("Flagged", in: "App"),
            Self.target("Deep", in: "App"),
        ])
        #expect(graph.dependencies[Self.target("Core", in: "Package")] == [])
    }

    @Test func `a target listed twice has its dependencies merged, and a dependency on itself is left out`() throws {
        let graph = try TargetGraph(contents: """
            Target dependency graph (3 targets)
            Target 'Macros' in project 'Package'
            ➜ Explicit dependency on target 'SwiftSyntax' in project 'swift-syntax'
            Target 'Macros' in project 'Package' (skipped due to 'Skip Dependencies' scheme option)
            ➜ Explicit dependency on target 'Macros' in project 'Package'
            ➜ Explicit dependency on target 'Shared' in project 'Package'
            """)

        #expect(graph.dependencies[Self.target("Macros", in: "Package")] == [
            Self.target("SwiftSyntax", in: "swift-syntax"),
            Self.target("Shared", in: "Package"),
        ])
    }

    @Test func `targets of the same name in different projects stay apart`() throws {
        let graph = try TargetGraph(contents: """
            Target dependency graph (3 targets)
            Target 'Core' in project 'First'
            ➜ Explicit dependency on target 'Core' in project 'Second'
            Target 'Core' in project 'Second' (no dependencies)
            """)

        #expect(graph.dependencies == [
            Self.target("Core", in: "First"): [Self.target("Core", in: "Second")],
            Self.target("Core", in: "Second"): [],
        ])
    }

    @Test(arguments: [
        "Build succeeded\n",
        "Target dependency graph (1 target)\n➜ Explicit dependency on target 'Core' in project 'Package'\n",
        "Target dependency graph (0 targets)\n",
        "Target dependency graph (1 target)\nTarget 'Core'\n",
    ])
    func `text that isn't a target graph fails to read`(contents: String) {
        #expect(throws: TargetGraphReadingError.self) {
            try TargetGraph(contents: contents)
        }
    }

    @Test func `a target graph file that is gone fails to read and says where it looked`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let path = directory.path.appending("gone.xcbuilddata").appending(TargetGraph.fileName)

        let error = #expect(throws: TargetGraphReadingError.self) {
            try TargetGraph(contentsOf: path)
        }

        #expect(error?.description.contains(path.string) == true)
    }

    @Test func `a run's log names its build description directory`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let log = directory.path.appending("build.log")
        try Data("""
            Command line invocation:
                /usr/bin/xcodebuild build -scheme App

            Build description signature: 0123456789abcdef
            Build description path: /DerivedData/App/Build/Intermediates.noindex/XCBuildData/0123456789abcdef.xcbuilddata

            ** BUILD SUCCEEDED **
            """.utf8).write(to: URL(filePath: log.string))

        #expect(try TargetGraph.buildDescriptionPath(inLog: log)
            == "/DerivedData/App/Build/Intermediates.noindex/XCBuildData/0123456789abcdef.xcbuilddata")
    }

    @Test func `a log without one names none`() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let log = directory.path.appending("build.log")
        try Data("xcodebuild: error: The project named \"App\" does not contain a scheme named \"Nope\".\n".utf8)
            .write(to: URL(filePath: log.string))

        #expect(try TargetGraph.buildDescriptionPath(inLog: log) == nil)
    }

    @Test func `dependents are found through targets in between`() {
        let graph = TargetGraph(dependencies: [
            Self.target("App"): [Self.target("Feature")],
            Self.target("Feature"): [Self.target("Core")],
            Self.target("Tests"): [Self.target("Core")],
            Self.target("Core"): [],
        ])

        #expect(graph.dependents(of: Self.target("Core"), among: [Self.target("App"), Self.target("Tests"), Self.target("Core")])
            == [Self.target("App"), Self.target("Tests")])
        #expect(graph.dependents(of: Self.target("App"), among: [Self.target("App")]) == [])
    }
}
