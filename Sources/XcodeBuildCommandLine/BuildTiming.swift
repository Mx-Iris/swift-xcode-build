import Foundation

/// What `xcresulttool get log --type build` reports: the build, and each of
/// its tasks as a section with a title, a start time, and a duration.
package struct BuildLog: Decodable, Sendable, Hashable {
    /// How long the build took, in seconds.
    package var duration: Double

    /// The tasks of the build, in the order they started.
    package var subsections: [BuildLogSection]

    private enum CodingKeys: String, CodingKey {
        case duration
        case subsections
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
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

    private enum CodingKeys: String, CodingKey {
        case title
        case startTime
        case duration
        case commandInvocationDetails
    }

    private struct CommandInvocationDetails: Decodable {
        var commandDetails: String?
    }

    package init(title: String, startTime: Double, duration: Double, targetName: String? = nil) {
        self.title = title
        self.startTime = startTime
        self.duration = duration
        self.targetName = targetName
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        let details = try container.decodeIfPresent(CommandInvocationDetails.self, forKey: .commandInvocationDetails)
        targetName = details?.commandDetails.flatMap(Self.targetName(inCommandDetails:))
    }

    static func targetName(inCommandDetails details: String) -> String? {
        guard let start = details.range(of: "(in target '") else {
            return nil
        }
        let rest = details[start.upperBound...]
        guard let end = rest.range(of: "'") else {
            return nil
        }
        return String(rest[..<end.lowerBound])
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

    package init(buildSeconds: Double, taskSeconds: Double, taskCount: Int, slowestTargets: [Target], slowestTasks: [Task]) {
        self.buildSeconds = buildSeconds
        self.taskSeconds = taskSeconds
        self.taskCount = taskCount
        self.slowestTargets = slowestTargets
        self.slowestTasks = slowestTasks
    }

    /// The timing of a build log. Only the log's top-level tasks count; the
    /// per-file sections under a batch compile would count its time twice.
    package init(log: BuildLog, listedCount: Int = BuildTiming.listedCount) {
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
            )
        )
    }

    /// How many tasks ran at once on average: task time over build time.
    package var parallelism: Double {
        buildSeconds > 0 ? taskSeconds / buildSeconds : 0
    }
}
