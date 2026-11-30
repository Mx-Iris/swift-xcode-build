import Foundation
package import System

/// A target as the target graph and the build log name it: its name and the
/// name of its project.
///
/// Xcode 27 names a package's product targets `<Library>-product`; Xcode 26
/// gives them the name of the library target itself, so there the two share
/// one identity.
package struct TargetIdentity: Sendable, Hashable, Comparable, CustomStringConvertible {
    package var name: String
    package var projectName: String

    package init(name: String, projectName: String) {
        self.name = name
        self.projectName = projectName
    }

    package static func < (left: TargetIdentity, right: TargetIdentity) -> Bool {
        (left.name, left.projectName) < (right.name, right.projectName)
    }

    /// `Name (Project)`.
    package var description: String {
        "\(name) (\(projectName))"
    }
}

/// Why a target graph, or the build description that holds it, can't be read.
package struct TargetGraphReadingError: Error, Sendable, Hashable, CustomStringConvertible {
    package var description: String

    package init(_ description: String) {
        self.description = description
    }
}

/// The target dependency graph Swift Build writes into each build
/// description, as `<description>/target-graph.txt`:
///
/// ```text
/// Target dependency graph (3 targets)
/// Target 'App' in project 'App'
/// ➜ Explicit dependency on target 'Core' in project 'Package'
/// Target 'Core' in project 'Package' (no dependencies)
/// ```
package struct TargetGraph: Sendable, Hashable {
    /// The file name of the graph inside a build description directory.
    package static let fileName = "target-graph.txt"

    /// Each target's direct dependencies. A target listed twice, as one
    /// configured for two platforms is, has both lists merged; a dependency
    /// on a target of the same identity is left out.
    package var dependencies: [TargetIdentity: Set<TargetIdentity>]

    package init(dependencies: [TargetIdentity: Set<TargetIdentity>]) {
        self.dependencies = dependencies
    }

    /// Reads the text of a target graph.
    package init(contents: String) throws(TargetGraphReadingError) {
        var lines = contents.split(whereSeparator: \.isNewline)[...]
        guard let header = lines.popFirst(), header.hasPrefix("Target dependency graph (") else {
            throw TargetGraphReadingError("it does not start with \"Target dependency graph (\"")
        }
        var dependencies: [TargetIdentity: Set<TargetIdentity>] = [:]
        var currentTarget: TargetIdentity?
        for line in lines {
            if line.hasPrefix("Target '") {
                guard let target = Self.target(in: line, after: "Target '") else {
                    throw TargetGraphReadingError("a target line does not name a target and a project: \(line)")
                }
                currentTarget = target
                if dependencies[target] == nil {
                    dependencies[target] = []
                }
            } else if line.hasPrefix("➜ ") {
                guard let currentTarget else {
                    throw TargetGraphReadingError("a dependency comes before any target: \(line)")
                }
                guard let dependency = Self.target(in: line, after: "target '") else {
                    throw TargetGraphReadingError("a dependency line does not name a target and a project: \(line)")
                }
                if dependency != currentTarget {
                    dependencies[currentTarget, default: []].insert(dependency)
                }
            }
        }
        guard !dependencies.isEmpty else {
            throw TargetGraphReadingError("it lists no targets")
        }
        self.init(dependencies: dependencies)
    }

    /// Reads the target graph file at `path`.
    package init(contentsOf path: FilePath) throws(TargetGraphReadingError) {
        guard let data = FileManager.default.contents(atPath: path.string) else {
            throw TargetGraphReadingError("\(path.string) is not there; Swift Build may have removed that build description since")
        }
        do {
            self = try TargetGraph(contents: String(decoding: data, as: UTF8.self))
        } catch {
            throw TargetGraphReadingError("\(path.string) can't be read: \(error)")
        }
    }

    /// The build description directory a run's log names on its
    /// `Build description path:` line, or `nil` when the build stopped before
    /// it had one.
    package static func buildDescriptionPath(inLog log: FilePath) throws(TargetGraphReadingError) -> FilePath? {
        guard let data = FileManager.default.contents(atPath: log.string) else {
            throw TargetGraphReadingError("the log \(log.string) can't be read")
        }
        let prefix = "Build description path: "
        let line = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .last { $0.hasPrefix(prefix) }
        return line.map { FilePath(String($0.dropFirst(prefix.count))) }
    }

    /// The targets among `targets` that depend on `target`, directly or
    /// through targets in between, whether those are among `targets` or not.
    package func dependents(of target: TargetIdentity, among targets: Set<TargetIdentity>) -> Set<TargetIdentity> {
        var dependentsByTarget: [TargetIdentity: [TargetIdentity]] = [:]
        for (dependent, targetDependencies) in dependencies {
            for dependency in targetDependencies {
                dependentsByTarget[dependency, default: []].append(dependent)
            }
        }
        var visited: Set<TargetIdentity> = []
        var pending = [target]
        while let next = pending.popLast() {
            for dependent in dependentsByTarget[next] ?? [] where visited.insert(dependent).inserted {
                pending.append(dependent)
            }
        }
        visited.remove(target)
        return visited.intersection(targets)
    }

    /// The target a line names after `marker`: `<marker>Name' in project 'Project'`.
    private static func target(in line: Substring, after marker: String) -> TargetIdentity? {
        guard let markerRange = line.range(of: marker) else {
            return nil
        }
        let rest = line[markerRange.upperBound...]
        guard let separator = rest.range(of: "' in project '") else {
            return nil
        }
        let projectAndRest = rest[separator.upperBound...]
        guard let projectEnd = projectAndRest.firstIndex(of: "'") else {
            return nil
        }
        return TargetIdentity(name: String(rest[..<separator.lowerBound]), projectName: String(projectAndRest[..<projectEnd]))
    }
}
