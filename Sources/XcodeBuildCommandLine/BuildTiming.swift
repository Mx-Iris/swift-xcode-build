import Foundation

/// What `xcresulttool get log --type build` reports: the build, and each of
/// its tasks as a section with a title, a start time, and a duration.
package struct BuildLog: Decodable, Sendable, Hashable {
    /// When the build started, in seconds since 1970. Planning comes between
    /// it and the first task.
    package var startTime: Double?

    /// How long the build took, in seconds.
    package var duration: Double

    /// The tasks of the build, in the order they started.
    package var subsections: [BuildLogSection]

    private enum CodingKeys: String, CodingKey {
        case startTime
        case duration
        case subsections
    }

    package init(startTime: Double? = nil, duration: Double, subsections: [BuildLogSection]) {
        self.startTime = startTime
        self.duration = duration
        self.subsections = subsections
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        subsections = try container.decodeIfPresent([BuildLogSection].self, forKey: .subsections) ?? []
    }
}

/// A task of a build, such as `Compiling Greeting.swift`.
package struct BuildLogSection: Decodable, Sendable, Hashable {
    package var title: String

    /// Seconds since 1970.
    package var startTime: Double

    /// Seconds.
    package var duration: Double

    /// The target the task belongs to, from its command details:
    /// `… (in target 'MinimalLibrary' from project 'MinimalPackage')`.
    package var targetName: String?

    /// The project of that target, from the same place.
    package var projectName: String?

    private enum CodingKeys: String, CodingKey {
        case title
        case startTime
        case duration
        case commandInvocationDetails
    }

    private struct CommandInvocationDetails: Decodable {
        var commandDetails: String?
    }

    package init(title: String, startTime: Double, duration: Double, targetName: String? = nil, projectName: String? = nil) {
        self.title = title
        self.startTime = startTime
        self.duration = duration
        self.targetName = targetName
        self.projectName = projectName
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        let details = try container.decodeIfPresent(CommandInvocationDetails.self, forKey: .commandInvocationDetails)
        let target = details?.commandDetails.map(Self.target(inCommandDetails:))
        targetName = target?.name
        projectName = target?.projectName
    }

    /// The target and project of `… (in target 'X' from project 'Y')`.
    static func target(inCommandDetails details: String) -> (name: String?, projectName: String?) {
        guard let start = details.range(of: "(in target '") else {
            return (nil, nil)
        }
        let rest = details[start.upperBound...]
        guard let end = rest.range(of: "'") else {
            return (nil, nil)
        }
        let name = String(rest[..<end.lowerBound])
        let afterName = rest[end.upperBound...]
        guard afterName.hasPrefix(" from project '") else {
            return (name, nil)
        }
        let project = afterName.dropFirst(" from project '".count)
        return (name, project.firstIndex(of: "'").map { String(project[..<$0]) })
    }
}

/// Where a build spent its time.
package struct BuildTiming: Sendable, Hashable {
    /// The time of a target: the time of its tasks added up, how many there
    /// were, and how long from the start of its first to the end of its last.
    package struct Target: Sendable, Hashable {
        package var name: String
        package var taskSeconds: Double
        package var taskCount: Int
        package var spanSeconds: Double

        package init(name: String, taskSeconds: Double, taskCount: Int, spanSeconds: Double) {
            self.name = name
            self.taskSeconds = taskSeconds
            self.taskCount = taskCount
            self.spanSeconds = spanSeconds
        }
    }

    /// A task and how long it took.
    package struct Task: Sendable, Hashable {
        package var title: String
        package var targetName: String?
        package var seconds: Double

        package init(title: String, targetName: String?, seconds: Double) {
            self.title = title
            self.targetName = targetName
            self.seconds = seconds
        }
    }

    /// How many targets and tasks a timing lists.
    package static let listedCount = 10

    /// Targets and tasks that took less are left out of the lists: an
    /// incremental build has dozens of them, and "0.0s" says nothing.
    package static let listedMinimumSeconds = 0.05

    /// How long the build took.
    package var buildSeconds: Double

    /// The time of all tasks added up; more than ``buildSeconds`` when tasks ran at once.
    package var taskSeconds: Double

    package var taskCount: Int

    /// The targets with the most task time, most first.
    package var slowestTargets: [Target]

    /// The tasks that took longest, longest first.
    package var slowestTasks: [Task]

    /// The chain of targets the build waited on; only with a target graph.
    package var criticalPath: CriticalPath?

    package init(
        buildSeconds: Double,
        taskSeconds: Double,
        taskCount: Int,
        slowestTargets: [Target],
        slowestTasks: [Task],
        criticalPath: CriticalPath? = nil
    ) {
        self.buildSeconds = buildSeconds
        self.taskSeconds = taskSeconds
        self.taskCount = taskCount
        self.slowestTargets = slowestTargets
        self.slowestTasks = slowestTasks
        self.criticalPath = criticalPath
    }

    /// The timing of a build log, with its critical path when there is a
    /// target graph. Only the log's top-level tasks count; the per-file
    /// sections under a batch compile would count its time twice.
    package init(log: BuildLog, targetGraph: TargetGraph? = nil, listedCount: Int = BuildTiming.listedCount) {
        let tasks = log.subsections
        var tasksByTarget: [String: [BuildLogSection]] = [:]
        for task in tasks {
            if let targetName = task.targetName {
                tasksByTarget[targetName, default: []].append(task)
            }
        }
        let targets = tasksByTarget.map { name, targetTasks in
            let start = targetTasks.map(\.startTime).min() ?? 0
            let end = targetTasks.map { $0.startTime + $0.duration }.max() ?? 0
            return Target(name: name, taskSeconds: targetTasks.map(\.duration).reduce(0, +), taskCount: targetTasks.count, spanSeconds: end - start)
        }
        self.init(
            buildSeconds: log.duration,
            taskSeconds: tasks.map(\.duration).reduce(0, +),
            taskCount: tasks.count,
            slowestTargets: Array(
                targets
                    .filter { $0.taskSeconds >= Self.listedMinimumSeconds }
                    .sorted { ($0.taskSeconds, $1.name) > ($1.taskSeconds, $0.name) }
                    .prefix(listedCount)
            ),
            slowestTasks: Array(
                tasks.enumerated()
                    .filter { $0.element.duration >= Self.listedMinimumSeconds }
                    .sorted { ($0.element.duration, $1.offset) > ($1.element.duration, $0.offset) }
                    .prefix(listedCount)
                    .map { Task(title: $0.element.title, targetName: $0.element.targetName, seconds: $0.element.duration) }
            ),
            criticalPath: targetGraph.flatMap { CriticalPath(log: log, targetGraph: $0, listedCount: listedCount) }
        )
    }

    /// How many tasks ran at once on average: task time over build time.
    package var parallelism: Double {
        buildSeconds > 0 ? taskSeconds / buildSeconds : 0
    }
}

extension BuildTiming {
    /// The chain of targets a build waited on: from the target that finished
    /// last, back through the dependency of each that finished last before it,
    /// to one whose dependencies did no work in the build.
    package struct CriticalPath: Sendable, Hashable {
        /// How many targets the chain has, listed or not.
        package var targetCount: Int

        /// When the first task started, in seconds since the build started;
        /// before it the build was planning.
        package var startSeconds: Double

        /// When the last target of the chain finished, in seconds since the build started.
        package var endSeconds: Double

        /// The steps that held the build up longest, in chain order.
        package var steps: [CriticalPathStep]

        /// The steps left out of ``steps``, and their delays added up.
        package var omittedStepCount: Int
        package var omittedSeconds: Double

        package init(
            targetCount: Int,
            startSeconds: Double,
            endSeconds: Double,
            steps: [CriticalPathStep],
            omittedStepCount: Int,
            omittedSeconds: Double
        ) {
            self.targetCount = targetCount
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.steps = steps
            self.omittedStepCount = omittedStepCount
            self.omittedSeconds = omittedSeconds
        }
    }

    /// A target on the critical path.
    package struct CriticalPathStep: Sendable, Hashable {
        package var target: TargetIdentity

        /// How much later than the step before it this target finished, which
        /// is what it added to the build; the first step counts from the first task.
        package var delaySeconds: Double

        /// When it finished, in seconds since the build started.
        package var endSeconds: Double

        /// How many targets that did work in the build depend on it, directly or not.
        package var dependentCount: Int

        package init(target: TargetIdentity, delaySeconds: Double, endSeconds: Double, dependentCount: Int) {
            self.target = target
            self.delaySeconds = delaySeconds
            self.endSeconds = endSeconds
            self.dependentCount = dependentCount
        }
    }
}

extension BuildTiming.CriticalPath {
    /// The critical path of a build log over a target graph, or `nil` when no
    /// target that did work is in the graph.
    ///
    /// Each target counts as finished when its last top-level task ended, and
    /// only targets in the graph take part. Walking back, a dependency that did
    /// no work is looked through to its own dependencies, and only dependencies
    /// that finished no later than the target count: a dependency's last tasks,
    /// such as signing, can end after a target that only needed its module.
    init?(log: BuildLog, targetGraph: TargetGraph, listedCount: Int) {
        guard let firstTaskStart = log.subsections.map(\.startTime).min() else {
            return nil
        }
        var endByTarget: [TargetIdentity: Double] = [:]
        for task in log.subsections {
            guard let name = task.targetName, let projectName = task.projectName else {
                continue
            }
            let target = TargetIdentity(name: name, projectName: projectName)
            guard targetGraph.dependencies[target] != nil else {
                continue
            }
            endByTarget[target] = max(endByTarget[target] ?? task.startTime + task.duration, task.startTime + task.duration)
        }
        /// The target of `targets` that finished last; the first by name among equals.
        func latest(of targets: some Sequence<TargetIdentity>) -> TargetIdentity? {
            targets.max { (endByTarget[$0] ?? 0, $1) < (endByTarget[$1] ?? 0, $0) }
        }
        /// The dependencies of `target` that did work, looking through those that did none.
        func workingDependencies(of target: TargetIdentity) -> Set<TargetIdentity> {
            var found: Set<TargetIdentity> = []
            var visited: Set<TargetIdentity> = [target]
            var pending = Array(targetGraph.dependencies[target] ?? [])
            while let next = pending.popLast() {
                guard visited.insert(next).inserted else {
                    continue
                }
                if endByTarget[next] != nil {
                    found.insert(next)
                } else {
                    pending += targetGraph.dependencies[next] ?? []
                }
            }
            return found
        }
        guard let last = latest(of: endByTarget.keys) else {
            return nil
        }
        var chain = [last]
        var current = last
        while let next = latest(of: workingDependencies(of: current).filter({ dependency in
            !chain.contains(dependency) && (endByTarget[dependency] ?? 0) <= (endByTarget[current] ?? 0)
        })) {
            chain.append(next)
            current = next
        }

        let buildStart = log.startTime ?? firstTaskStart
        let workingTargets = Set(endByTarget.keys)
        var previousEnd = firstTaskStart
        var steps: [BuildTiming.CriticalPathStep] = []
        for target in chain.reversed() {
            let end = endByTarget[target] ?? previousEnd
            steps.append(BuildTiming.CriticalPathStep(
                target: target,
                delaySeconds: end - previousEnd,
                endSeconds: end - buildStart,
                dependentCount: targetGraph.dependents(of: target, among: workingTargets).count
            ))
            previousEnd = end
        }
        let listed = steps.enumerated()
            .filter { $0.element.delaySeconds >= BuildTiming.listedMinimumSeconds }
            .sorted { ($0.element.delaySeconds, $1.offset) > ($1.element.delaySeconds, $0.offset) }
            .prefix(listedCount)
            .sorted { $0.offset < $1.offset }
        let listedOffsets = Set(listed.map(\.offset))
        let omitted = steps.enumerated().filter { !listedOffsets.contains($0.offset) }.map(\.element)
        self.init(
            targetCount: steps.count,
            startSeconds: firstTaskStart - buildStart,
            endSeconds: previousEnd - buildStart,
            steps: listed.map(\.element),
            omittedStepCount: omitted.count,
            omittedSeconds: omitted.map(\.delaySeconds).reduce(0, +)
        )
    }
}
