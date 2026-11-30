# 0003 - `--timing` 加上关键路径：构建最后在等哪一串 target

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-11-30
- **最后更新**: 2026-11-30
- **所属愿景**: 无
- **关联提案**: [0002 命令行工具 swift-xcode-build](0002-command-line-tool.md)（`--timing` 由它的第 8 步引入，本提案在其上追加）
- **实现分支 / PR**: `feature/critical-path-timing`（已合进 `main` 并删除）
- **配套文档**: [使用指南](../Guides/CommandLineTool.md)的「关键路径」一节、[实现说明](../Internal/CommandLineToolImplementation.md)第 14 条
- **网页版**: 同目录同名的 `.html`

## 摘要

`--timing` 现在列出最慢的 target 和任务，但说不出构建为什么要这么久：几十个 target 并行编译，单看哪个最慢，不知道是谁在拖整个构建。本提案给耗时一节加上**关键路径**：从最后完成的 target 往回，每一步找它的依赖里最后完成的那个，得到构建实际在等的一串 target；每一步写出它把构建拖后了多少秒、何时完成、本次构建里有多少 target 直接或间接依赖它；第一个任务开始之前的规划时间单独写出。依赖图读 Swift Build 每次构建都写在 DerivedData 里的 `target-graph.txt`，路径就印在 xcodebuild 的日志里；耗时用结果包里已经在读的构建日志。不替换构建服务，Xcode 27.2 与 26.6 都适用。

## 动机

- **Tuist 的文章《Teaching AI to Read Xcode Builds》最看重的就是这一项**：它用依赖图加耗时算出关键路径（Wikipedia iOS 工程里 `WMF` → `ContinueReadingWidget` → `Wikipedia`），并按「耗时 × 依赖它的 target 数」给瓶颈打分。0002 第二批落地时判断「依赖图只有构建服务的协议里有」，所以没做。
- **这个判断不对**：2026-11-30 查 swift-build 源码与真实 DerivedData，依赖图在磁盘上就有（见前期调研）。
- **现在的 `--timing` 会误导**：XCOrganizer 一次 83 秒的全量构建里，`FrameworkToolbox` 在第一个任务开始后 0.8 秒就开工、38.5 秒后才完成，按跨度排它很靠前；但它大部分时间在等 swift-syntax 的宏。真正拖住构建的是 `SwiftSyntaxMacros_Aggregation`，一步就让后面多等了 17.3 秒。只看「最慢的 target」得不出这个结论。
- **agent 改构建配置时需要它**：拆模块、调依赖、判断某个宏包值不值得留，都要先知道构建在等谁。

## 前期调研

- **依赖图写在磁盘上**：Swift Build 生成构建描述时把 target 依赖图写成文本 `target-graph.txt`，放在构建描述目录里（swift-build `Sources/SWBTaskExecution/BuildDescription.swift:136` 的 `targetGraphPath`，`BuildDescriptionManager.swift:609` 写入）。内容由 `TargetDependencyResolver.swift:197` 的 `dependencyGraphDiagnostic` 生成：
  - 第一行 `Target dependency graph (N targets)`；
  - 每个 target 一行 `Target 'X' in project 'Y'`，可能带 ` (no dependencies)` 或 ` (skipped due to 'Skip Dependencies' scheme option)`；
  - 它的每个依赖一行，以 `➜ ` 开头：`Explicit dependency on target 'Z' in project 'W'`，或 `Implicit dependency on target … via file '…' in build phase '…'`、`… via options '…' in build setting '…'`、`Dependency on target … via transitive dependency through '…'`。
  - 同一个 target 为两个平台各配置一次时，同名同工程的行会出现两次。
- **两个 Xcode 版本都有**：Xcode 27.2（XCOrganizer，160 个 target、780 条依赖）与 26.6（`XCOrganizer-ProjectWorkflows-Xcode26`）的 DerivedData 里都找到了这个文件。swift-build 开源首个提交（2025-02-01）就有它。
- **日志里印着本次用的构建描述**：每次 build / test 的日志里正好一行 `Build description path: <DD>/Build/Intermediates.noindex/XCBuildData/<signature>.xcbuilddata`（XCOrganizer 与 FrameworkToolbox 的 build、test 日志各查了几次，都是一行）。构建描述是缓存复用的，复用时照样印这一行，目录里的 `target-graph.txt` 是生成时写的那份。
- **旧的构建描述会被清掉**：XCOrganizer 11-30 03:12 那次运行的构建描述目录已经不在了（Swift Build 按 `prior-build-descriptions.txt` 只留最近几份）。所以关键路径要在运行结束时就算好、存进报告，事后补算可能读不到图。
- **名字对得上**：构建日志每个任务的命令详情里写着 `(in target 'X' from project 'Y')`，与图里的 `Target 'X' in project 'Y'` 是同一对名字。XCOrganizer 那次构建里实际干了活的 109 个 target，只有 `OSToolboxdynamic-product` 不在图里。
- **构建日志根节点有 `startTime`**：27.2 与 26.6 的 `log-build.json` 夹具都有，可作「构建开始」。它与第一个任务之间是规划（解析工程、生成构建描述）：夹具的小 package 只差约 10 毫秒，XCOrganizer 的全量构建差 14.7 秒。
- **原型（2026-11-30，一次性 Python 脚本，未入库）**：在 XCOrganizer 83.0 秒、3429 个任务的全量构建上，按下文算法得到 24 个 target 的链：第一个任务在第 14.7 秒开始，swift-syntax 的 10 个聚合 target 到第 48.5 秒（其中 `SwiftSyntaxMacros_Aggregation` 一步 17.3 秒）→ `FrameworkToolboxMacros` → FrameworkToolbox 的 5 个 → UIFoundation 的 4 个 → XCOrganizer 的 4 个，最后一个 `XCOrganizer` 在第 82.6 秒完成，与构建结束只差 0.4 秒。拖得最久的 10 步合计 56.0 秒，其余 14 步合计 11.8 秒。13.2 秒的增量构建只得到 2 个 target，符合预期。
- **构建服务协议里没有依赖图**：普通构建时不发；`DependencyGraphResponse` 只回应客户端主动发的 `ComputeDependencyGraphRequest`（`Sources/SWBProtocol/DependencyGraphMessages.swift`）。XCOrganizer 那种插在 xcodebuild 与 `SWBBuildService` 之间的转发程序（`SWBBUILDSERVICE_PATH`）也看不到它。
- **target 跨度不能直接相加**：Swift Build 让依赖方提前开工（扫描依赖、生成辅助文件），target 的首个任务往往在依赖完成前很久就开始，跨度互相大段重叠（上面的 `FrameworkToolbox` 就是例子）。所以本方案按「完成时间」往回找，不把跨度相加。

## 提议方案

`--timing` 的耗时一节在「最慢的 target」之前加上关键路径：

```text
timing: 1m10s building, 6m46s in 3437 tasks, 5.7× at once
critical path: 21 targets, done 1m10s into the build
  +27.2s  SwiftSyntax509_Aggregation (swift-syntax), done at 27.2s, 59 targets wait on it
  +7.8s   SwiftSyntax_Aggregation (swift-syntax), done at 35.0s, 58 targets wait on it
  +1.7s   SwiftBasicFormat_Aggregation (swift-syntax), done at 36.7s, 54 targets wait on it
  +4.9s   MacroToolbox (FrameworkToolbox), done at 43.3s, 22 targets wait on it
  …
  +5.8s   XCOrganizer (XCOrganizer), done at 1m10s
  11 more steps, 5.9s together
slowest targets: …
```

（实现完成后在 XCOrganizer 一次全量构建上的实际输出，省略了中间 5 步。规划时间不到 0.05 秒时，第一行不写「the first task started at …」。）

- **怎么找**：从最后完成的 target 出发，每一步在它的依赖里找最后完成的那个；依赖本次没干活（全是最新的），就看穿它，去看它的依赖。直到再没有干过活的依赖为止。得到的是这次构建**实际**在等的那一串，不是图上理论最长的路。
- **每一步写什么**：`+N` 是它把构建拖后了多少——它的完成时间减去链上前一步的完成时间（第一步减第一个任务的开始，规划时间不算在它头上）；`done at` 是它在构建开始后第几秒完成；`N targets wait on it` 是本次干过活的 target 里有多少直接或间接依赖它，为 0 时不写。
- **只列拖得最久的**：按 `+N` 取最大的 10 步，按链上的先后列出；不到 0.05 秒的不列；其余合成一行 `N more steps, X together`。
- **依赖图从哪来**：读本次运行日志里的 `Build description path:`，打开那个目录下的 `target-graph.txt`。读不到（构建在生成构建描述之前就停了、目录已被 Swift Build 清掉、文件格式不认得）时，加一行 `note: no critical path: <原因>`，别的耗时照常，退出状态不变。
- **存进报告**：关键路径随耗时一起写进 `<运行名>.json`，`report --timing` 原样读出，不再读图。存下的报告没有耗时、`report --timing` 现读结果包时，也照上面的办法找图，找不到就加那行 note。
- **JSON**：`timing.criticalPath` 为 `null` 或对象 `{targetCount, startSeconds, endSeconds, steps: [{target, project, delaySeconds, endSeconds, dependentCount}], omittedStepCount, omittedSeconds}`。只加字段，`schemaVersion` 仍为 1（工具未发布，0002 第二批加 `signal`、`timing` 时同样处理）。

### 非目标

- 不做图上理论最长路径与「耗时 × 依赖数」的瓶颈分：理由见「替代方案考量」。
- 不移植 XCOrganizer 的转发程序；编译缓存命中数、被跳过的任务、「为什么重编」不在本次范围。
- `compare` 不比较关键路径；存下的报告里有，日后需要再加。
- 「最慢的 target」仍按 target 名汇总，不改成按「target + 工程」区分。
- 不解析 `description.msgpack`、`build.db` 等别的构建描述文件。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/XcodeBuildCommandLine/TargetGraph.swift` · `TargetIdentity`、`TargetGraph`、`TargetGraphReadingError` | 新增 | 解析 `target-graph.txt`；从运行日志里找 `Build description path:`；求某个 target 的全部依赖方 | 依赖图的来源 | 1 |
| `Tests/Fixtures/Outputs/Xcode-{27.2,26.6}/target-graph.txt` | 新增 | 两个版本编 `MinimalPackage` 时录下的依赖图 | 解析测试不依赖真实构建 | 1 |
| `Tests/XcodeBuildCommandLineTests/TargetGraphTests.swift` | 新增 | 解析、重复行合并、日志里找路径 | 第 1 步的行为清单 | 1 |
| `Sources/XcodeBuildCommandLine/BuildTiming.swift` · `BuildLog`、`BuildLogSection` | 修改 | `BuildLog` 读根节点的 `startTime`；`BuildLogSection` 除 target 名外再读工程名 | 关键路径要按「target + 工程」认 target、要知道构建何时开始 | 2 |
| `Sources/XcodeBuildCommandLine/BuildTiming.swift` · `BuildTiming`、`BuildTiming.CriticalPath`、`BuildTiming.CriticalPathStep` | 修改 / 新增 | `init(log:targetGraph:listedCount:)` 算出 `criticalPath` | 关键路径本身 | 2 |
| `Tests/XcodeBuildCommandLineTests/TimingAndRunTests.swift` | 修改 | 关键路径的算法测试（手写的日志与图） | 第 2 步的行为清单 | 2 |
| `Sources/XcodeBuildCommandLine/ResultBundleReader.swift` · `addTiming(to:)` | 修改 | 读完构建日志后，经 `report.logPath` 找图并传给 `BuildTiming`；找不到时加 note | 运行时与 `report --timing` 共用 | 3 |
| `Sources/XcodeBuildCommandLine/ActionReport.swift` · `ActionReportRenderer.timingLines`、`ActionReportJSON.Timing` | 修改 | 文本加 `critical path:` 几行；JSON 加 `timing.criticalPath`，能读回 | 输出与存档 | 3 |
| `Tests/XcodeBuildCommandLineTests/TimingAndRunTests.swift`、`ReportTests.swift`、`ActionRunnerTests.swift` | 修改 | 渲染、JSON 往返、运行时读图、读不到图的 note | 第 3 步的行为清单 | 3 |
| `Tests/XcodeBuildCommandLineTests/RealBuildTests.swift` | 修改 | `SWIFT_XCODE_BUILD_TESTS_BUILD=1` 时真实构建带 `--timing`，报告里有关键路径 | 端到端 | 3 |
| `Documentations/Guides/CommandLineTool.md` | 修改 | `--timing` 一节与 JSON 字段表 | 调用方契约 | 3 |
| `Documentations/Internal/CommandLineToolImplementation.md` | 修改 | 第 10 条之后加一条：图从哪来、为什么按完成时间往回找、旧构建描述会被清 | 维护者要知道的决定 | 3 |
| `Documentations/Glossary.md` | 修改 | 登记「关键路径」 | 新术语 | 3 |
| `README.md` | 修改 | `--timing` 那一条加上关键路径 | 对外说明 | 3 |

## 架构图

改了什么：

```text
XcodeBuildCommandLine
├── + TargetGraph.swift
│     ├── + TargetIdentity                 name + project, as the graph and the build log name a target
│     └── + TargetGraph                    parsed target-graph.txt; dependencies; dependents(of:among:)
├── ~ BuildTiming.swift
│     ├── ~ BuildLog                       + startTime
│     ├── ~ BuildLogSection                + projectName (from "(in target 'X' from project 'Y')")
│     └── ~ BuildTiming                    + criticalPath: CriticalPath?   init(log:targetGraph:listedCount:)
├── ~ ResultBundleReader.addTiming(to:)    + finds and reads the target graph through report.logPath
└── ~ ActionReport.swift                   + "critical path:" lines; + timing.criticalPath in JSON
```

一次带 `--timing` 的运行：

```text
ActionRunner.perform
└─ xcodebuild … (log → D/Logs/swift-xcode-build/build-<timestamp>.log)
   └─ ResultBundleReader.addTiming(to: &report)
      ├─ xcresulttool get log --type build ──▶ BuildLog (startTime, tasks with target and project)
      ├─ + TargetGraph.buildDescriptionPath(inLog: report.logPath)
      │      "Build description path: D/Build/Intermediates.noindex/XCBuildData/<signature>.xcbuilddata"
      ├─ + TargetGraph(contentsOf: <that directory>/target-graph.txt)
      │      missing or unreadable → note "no critical path: …", targetGraph = nil
      └─ BuildTiming(log:targetGraph:)
           ├─ slowestTargets, slowestTasks              unchanged
           └─ + criticalPath
                last-finished target
                  ← its latest-finished dependency (looking through targets that did no work)
                  ← … until no dependency did any work
→ report text / JSON, saved as build-<timestamp>.json with the critical path
```

## 详细设计

```swift
/// A target as the target graph and the build log name it.
package struct TargetIdentity: Sendable, Hashable, Comparable {
    package var name: String
    package var projectName: String
}

/// The target dependency graph Swift Build writes into each build description
/// (`<description>/target-graph.txt`).
package struct TargetGraph: Sendable, Hashable {
    /// Each target's direct dependencies; a target listed twice (two platforms) has both lists merged.
    package var dependencies: [TargetIdentity: Set<TargetIdentity>]

    package init(contents: String) throws(TargetGraphReadingError)
    package init(contentsOf path: FilePath) throws(TargetGraphReadingError)

    /// The build description directory a run's log names on its `Build description path:` line,
    /// or `nil` when the build stopped before it had one.
    package static func buildDescriptionPath(inLog log: FilePath) throws(TargetGraphReadingError) -> FilePath?

    /// The targets among `targets` that depend on `target`, directly or through other targets.
    package func dependents(of target: TargetIdentity, among targets: Set<TargetIdentity>) -> Set<TargetIdentity>
}

package struct TargetGraphReadingError: Error, Sendable, Hashable, CustomStringConvertible {
    package var description: String
}

extension BuildTiming {
    /// The chain of targets the build waited on, from the first to the one that finished last.
    package struct CriticalPath: Sendable, Hashable {
        package var targetCount: Int
        /// When the first task started, in seconds since the build started; before it the build was planning.
        package var startSeconds: Double
        /// When the last target finished, in seconds since the build started.
        package var endSeconds: Double
        /// The steps that held the build up longest, in path order.
        package var steps: [CriticalPathStep]
        package var omittedStepCount: Int
        package var omittedSeconds: Double
    }

    package struct CriticalPathStep: Sendable, Hashable {
        package var target: TargetIdentity
        /// How much later than the step before it finished: what it added to the build.
        package var delaySeconds: Double
        package var endSeconds: Double
        /// The targets of this build that wait on it, directly or not.
        package var dependentCount: Int
    }

    package init(log: BuildLog, targetGraph: TargetGraph? = nil, listedCount: Int = BuildTiming.listedCount)
}
```

**解析 `target-graph.txt`**：逐行读。以 `Target '` 开头的行是一个 target，取 `Target '(名字)' in project '(工程)'`；以 `➜ ` 开头的行是上一个 target 的依赖，取其中 `target '(名字)' in project '(工程)'`。第一行不是 `Target dependency graph (` 开头、或依赖行出现在任何 target 之前，抛 `TargetGraphReadingError`。名字里带 `' in project '` 的 target 会读错，接受这个限制。

**算关键路径**：

1. 对构建日志的每个顶层任务，按它的 `(target, project)` 汇总出每个 target 的完成时间（任务开始加耗时的最大值）。没有 target 的任务不参加。
2. 只看在图里、本次干过活的 target。取完成最晚的为终点（同时完成按名字排序取第一个）。
3. 从终点往回：在当前 target 的直接依赖里，干过活的就是候选；没干活的，换成它自己的直接依赖再看（记录已看过的，防环）。候选只留不晚于当前 target 完成的、且不在链上的；其中取完成最晚的，加进链里；没有候选就停。
4. 链翻转成从头到尾。构建开始取根节点的 `startTime`（没有时用最早任务的开始）；`startSeconds` = 最早任务的开始 − 构建开始。每一步的 `delaySeconds` = 它的完成时间 − 前一步的完成时间，第一步减最早任务的开始；`endSeconds` 从构建开始算。`dependentCount` = `dependents(of:among: 干过活的 target)` 的个数。
5. `delaySeconds` 不到 `listedMinimumSeconds`（0.05）的不列；其余按 `delaySeconds` 取最大的 `listedCount`（10）个，按链上的先后排；没列的个数与 `delaySeconds` 之和记进 `omittedStepCount`、`omittedSeconds`。
6. 没有图、或没有任何干过活的 target 在图里时，`criticalPath` 为 `nil`。

**文本**：在 `timing:` 那行之后、`slowest targets:` 之前：

```text
critical path: <targetCount> targets, done <endSeconds> into the build[; the first task started at <startSeconds>]
  +<delay>  <target> (<project>), done at <endSeconds>[, <dependentCount> targets wait on it]
  <omittedStepCount> more steps, <omittedSeconds> together
```

单复数照现有规则（`1 target`、`1 more step`）。时间用现有的 `describe(seconds:)`。

**JSON**：

```json
"criticalPath": {
  "targetCount": 24,
  "startSeconds": 14.7,
  "endSeconds": 82.6,
  "steps": [
    {"target": "SwiftSyntaxMacros_Aggregation", "project": "swift-syntax", "delaySeconds": 17.3, "endSeconds": 45.0, "dependentCount": 49}
  ],
  "omittedStepCount": 14,
  "omittedSeconds": 11.8
}
```

秒数照现有 `Timing` 的做法保留两位小数。没有图时为 `null`。

## 替代方案考量

- **移植 XCOrganizer 的转发程序，从构建服务的消息里拿**：普通构建时协议里没有依赖图（见前期调研），转发程序也拿不到；它能多给的是编译缓存命中数、被跳过的任务和「为什么重编」，代价是协议没有版本握手、工具要多带一个辅助程序。本次只要关键路径，否。
- **照文章求图上的最长路径，把各 target 的耗时相加**：Swift Build 让 target 提前开工，跨度大段重叠，相加的结果可能比整个构建还长（文章自己的例子里关键路径 955 秒、整个构建 457 秒），读不出构建实际在等谁。按完成时间往回找，得到的每一步都是真实发生的等待。否。
- **文章的瓶颈分（耗时 × 依赖它的 target 数）**：同样建立在跨度上，会把「开工早、结束晚」的 target 排在前面。改成在关键路径每一步旁边写出依赖它的 target 数，信息相同、不另造一个分数。否。
- **自己向构建服务发 `ComputeDependencyGraphRequest`**：要另开会话、把整个工程的 PIF 传过去，等于自己当一个 Xcode。否。
- **读 `description.msgpack` 里的 `targetDependencies`**：二进制序列化格式，随版本变；`target-graph.txt` 是同一份数据的文本形式。否。
- **事后按需读图（只在 `report --timing` 时算）**：旧的构建描述会被 Swift Build 清掉，事后可能读不到。运行时就算好存下。否。

## 影响

### 源码兼容性（source compatibility）

纯新增。`XcodeBuild` 模块的公开 API 不变；新类型都在 `XcodeBuildCommandLine`（不是 product），访问级别 `package`。命令行没有新选项；`--timing` 的文本多几行，JSON 的 `timing` 多一个字段 `criticalPath`，已有字段不变。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`XcodeBuildCommandLine` 与它的测试 target。
- XCOrganizer 依赖本包的 `XcodeBuild` product，不依赖命令行 target，不受影响。
- 读 JSON 的调用方（目前只有 agent）：多一个可为 `null` 的字段，按字段名读的不受影响。

### 文档与示例

使用指南的 `--timing` 一节与 JSON 字段表、实现说明加一条、术语表登记「关键路径」、README 的 `--timing` 一条。

## API 演进与废弃策略

- 没有被替代的旧 API。
- JSON 只加字段，`schemaVersion` 保持 1；命令行在 0.x 期间可调整，改动同批更新使用指南。
- 不涉及 semver major 跃迁。

## 落地步骤

1. **读依赖图**（已完成）—— 改动地图第 1–3 行
   - 行为：`a recorded target graph lists each target with its dependencies`（27.2 与 26.6 夹具）
   - 行为：`explicit, implicit, and transitive dependency lines all count as dependencies`
   - 行为：`a target listed twice has its dependencies merged, and a dependency on itself is left out`
   - 行为：`targets of the same name in different projects stay apart`
   - 行为：`text that isn't a target graph fails to read`；`a target graph file that is gone fails to read and says where it looked`
   - 行为：`a run's log names its build description directory`；`a log without one names none`
   - 行为：`dependents are found through targets in between`

2. **算关键路径**（已完成）—— 改动地图第 4–6 行
   - 行为：`the build log gives each task's project and the build's start, and a recorded build has a critical path`（27.2 与 26.6 夹具）
   - 行为：`the critical path follows the dependency that finished last, back from the target that finished last`
   - 行为：`a dependency that did no work is looked through to the targets it depends on`
   - 行为：`a dependency that finished after the target isn't one it waited on`
   - 行为：`each step's delay is the time from the step before it finished, and the first step's from the first task`
   - 行为：`only the steps that held the build up longest are listed, in path order, and the rest are counted`
   - 行为：`a step says how many targets of the build wait on it`
   - 行为：`targets missing from the graph take no part`
   - 行为：`without a graph there is no critical path and the rest of the timing stands`

3. **接进报告、存档与文档**（已完成）—— 改动地图第 7–14 行
   - 行为：`--timing adds where the build spent its time, with the critical path from the target graph the run's log names`
   - 行为：`a target graph that can't be found leaves the critical path out and says so`（日志里没有路径、目录已不在）
   - 行为：`the critical path is listed after the timing line`（规划时间不到 0.05 秒时第一行不写它）
   - 行为：`a saved report keeps its critical path`
   - 行为：`--timing finds the critical path through the build's own target graph`（`SWIFT_XCODE_BUILD_TESTS_BUILD=1`）
   - 全部测试在 Xcode 27.2 与 26.6 下各跑一遍；在 XCOrganizer 的全量构建上实测一次，对照原型的结果。

**收尾时必须判断两件事**（判断结果写进决策日志，不允许沉默跳过）：

- **要不要配套专题文章** —— 使用指南与实现说明已有，按改动地图更新；不另写新文章。
- **有没有引入新术语** —— 「关键路径」，登记进 `Documentations/Glossary.md`。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-11-30 | Created as Draft | 核对 XCOrganizer 的构建服务转发程序能否做到 Tuist 文章里的分析时发现：依赖图不在协议里，却每次都写在 DerivedData 的 `target-graph.txt`，日志里有路径。用户选择给 `--timing` 加关键路径，不移植转发程序 |
| 2026-11-30 | 按完成时间往回找，不求图上最长路径 | target 跨度大段重叠，相加得不出构建实际在等谁；依赖它的 target 数直接写在每一步旁边，代替文章的瓶颈分 |
| 2026-11-30 | 规划时间单独写出 | 原型发现大工程的第一个任务要到构建开始后十几秒才开始；算进第一步会把规划误记成某个 target 拖的 |
| 2026-11-30 | Accepted | 用户批准，开始实现 |
| 2026-11-30 | In Progress | 第 1 步完成：夹具取自当天真实构建测试留下的 DerivedData（`MinimalPackage`，27.2 与 26.6 各一份） |
| 2026-11-30 | 丢掉「依赖自己」的边 | Xcode 26.6 里 package 的 product target 与 library target 同名同工程（都叫 `MinimalLibrary`），图里出现自己依赖自己；构建日志也分不出这两个，只能合成一个 target，自环丢掉 |
| 2026-11-30 | 只看不晚于当前 target 完成的依赖 | 依赖方可能只等依赖的模块，依赖的收尾任务（签名之类）比它还晚结束；不加这条，往回找会走到晚于它完成的依赖，「多等了几秒」算成负数 |
| 2026-11-30 | `targetGraph` 参数给默认值 `nil` | 原有不需要关键路径的调用点不用改 |
| 2026-11-30 | 构建日志里没有任何 target 的任务时不找图 | 构建在任何 target 干活之前就停了，没有关键路径可言，不加那行 note |
| 2026-11-30 | 规划时间不到 0.05 秒时第一行不写它 | 实测 XCOrganizer 的全量构建把规划也记成任务（`Create build description`、`Compute target dependency graph`），第一个任务随构建开始，「started at 0.0s」是废话 |
| 2026-11-30 | 更正：JSON 秒数保留两位小数 | 提案原写一位，现有 `Timing` 实际保留两位（`rounded` 取百分之一秒），关键路径照它 |
| 2026-11-30 | 实现完成，待用户看过后收尾 | Xcode 27.2 与 26.6 下全部 206 个测试通过，都含 `SWIFT_XCODE_BUILD_TESTS_BUILD=1` 的真实构建（之后只改了输出格式，又在两个版本下各跑了一遍单元测试）。在 XCOrganizer 上清掉 `Build/` 全量构建一次：1 分 10 秒、3437 个任务，关键路径 21 个 target，与原型的形状一致（swift-syntax → FrameworkToolbox → UIFoundation → XCOrganizer），单步最久的是 `SwiftSyntax509_Aggregation` 27.2 秒。文档：使用指南加「关键路径」一节与 JSON 字段，实现说明加第 14 条，术语表登记「关键路径」，README 的 `--timing` 一条同步；不另写新文章 |
| 2026-11-30 | Implemented，编号 0003 | 用户看过后收尾，合进 `main`；落地前验证沿用实现完成时的结果（两个 Xcode 下全部 206 个测试通过，含真实构建）。没有未完成的小项；非目标里的编译缓存命中数、`compare` 比较关键路径留待以后。文档：使用指南的「关键路径」一节与 JSON 字段、实现说明第 14 条、术语表「关键路径」、README 都已随实现同步，不需要另写文章；0002 的决策日志补一行指向本提案 |
