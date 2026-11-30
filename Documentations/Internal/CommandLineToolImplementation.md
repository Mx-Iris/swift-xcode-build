# 命令行工具 swift-xcode-build：实现说明

> 配套提案见 [命令行工具 swift-xcode-build：替代 XcodeBuildMCP 的构建与测试入口](../Evolutions/0002-command-line-tool.md)，关键路径（第 14 条）见 [`--timing` 加上关键路径](../Evolutions/draft-critical-path-timing.md)；调用方契约见[使用指南](../Guides/CommandLineTool.md)。
> 本文记录**实际落地的实现**、读结果包时踩到的坑与已知降级，面向维护者。
> 文中 xcodebuild 与 xcresulttool 的行为都在 Xcode 27.2 和 Xcode 26.6 上实测过。

## 背景与目标

`swift-xcode-build` 用本包的 `XcodeBuild` 模块驱动 xcodebuild，替代 agent 原来当作第一级构建工具的 XcodeBuildMCP CLI。它只做 `build`、`test`、`schemes`、`app-path`、`report`、`compare` 六个子命令，报告里的错误、警告和失败的测试都从每次新建的结果包里读，不解析日志文本。完整动机见提案。

## 关键设计决策

### 1. 逻辑在 `XcodeBuildCommandLine`，入口只做参数解析

`XcodeBuildCommandLine` 是 target 不是 product：拼请求、选设备、跑 xcodebuild、读结果包、渲染报告都在这里，符号用 `package` 访问级别，测试直接调用。`SwiftXcodeBuildCommand` 只有 ArgumentParser 的子命令和退出状态的换算（`CommandEnvironment.fail`）。`XcodeBuild` 的公开 API 没有因此改动，结果包的模型也不公开。

### 2. 经 `PATH` 找 xcodebuild

`ExecutableLocator` 先在 `PATH` 里找 `xcodebuild`，找不到才用 `/usr/bin/xcodebuild`，设给 `XcodeBuildTool.executablePath`。这样构建槽位放在 `PATH` 前面的替身日后能拦住它；库本身的默认值不变。

### 3. 结果包里的行列号从 0 开始

`ResultIssue.sourceURL` 是带 `#…&StartingLineNumber=2&StartingColumnNumber=4…` 片段的 file URL。编译器打印 `Broken.swift:3:5` 的同一个错误，结果包记成行 2、列 4。`SourceLocation` 加 1 换算成编译器的写法。

显示路径时，当前目录与文件路径都先解析符号链接再比较：Foundation 的 `resolvingSymlinksInPath()` 会把 `/private/tmp` 变成 `/tmp`，只解析一边就判断不出文件在当前目录之内。

### 4. 失败测试的位置要读测试树

`get test-results summary` 的失败条目有 `testIdentifierString`，但没有源码位置。有失败时再读一次 `get test-results tests`：

- Xcode 27 的失败节点带 `sourceLocation`（`filePath`、`lineNumber`，从 1 开始）。
- Xcode 26 没有这个字段，只在失败消息前面写 `File.swift:6: `，`TestNode` 从消息里解析，只有文件名。

摘要和测试树按 target、测试标识和出现顺序一一对应（`TestTree.locating(_:)`）：同一个测试失败多次时，第 N 条摘要对第 N 个失败节点。测试树读不出来时失败照样列出，只是没有位置。

### 5. 结果包解释不了失败时附日志摘录

两种情况结果包解释不了失败：xcodebuild 根本没写结果包（用法错误），或者构建开始前就失败——这时结果包里只有一条 `issueType` 为 `Uncategorized`、消息为 `xcodebuild encountered an error (N)` 的占位错误（例如 scheme 名写错）。报告这时附 `LogExcerpt`：日志里含 `error:` 的行，最多 20 行；一行都没有就是最后 30 行非空行。查询类子命令（`schemes`、`app-path`）失败时同理，`FailureMessage` 只印 xcodebuild 自己的 `error:` 行。

### 6. 编译失败的 test 动作不写测试计数

test 动作在编译阶段就失败时，`test-results summary` 照样给出全是 0 的计数。「0 passed, 0 failed」容易被读成跑了 0 个测试，所以计数全为 0 且有错误时 `tests` 为空（JSON 里是 `null`）。

### 7. 去掉重复和没用的条目

`ReportedIssue.withoutNoise` 在渲染前过滤：

- 完全相同的条目只留一条。
- 宏展开临时文件（路径含 `/swift-generated-sources/`、文件名以 `@__swiftmacro_` 开头）里的条目，宏调用处也报了同样的消息时，只留调用处那条。
- 占位错误 `xcodebuild encountered an error (N)` 不列。
- 有别的错误时，不列没有位置的 `Testing cancelled because the build failed.`。

警告数按过滤之后算，与列出来的条数一致。

### 8. 模拟器没点名时挑一台具体的，不用 generic destination

`generic/platform=iOS Simulator` 会把 `ARCHS` 里的架构都编一遍：同一个夹具 package 编了 13 个 arm64 和 13 个 x86_64 的编译任务，具体模拟器只有 13 个 arm64。所以 `build` 也跑一次 `-showdestinations`，取系统版本最高的模拟器，同版本 iPhone 优先。`app-path` 不构建，没点名模拟器时仍用 generic destination。

### 9. 总是跳过插件与宏的校验

`build` / `test` 都带 `-skipPackagePluginValidation` 与 `-skipMacroValidation`。没关宏校验的机器上，依赖包里未被信任的宏会让无人值守的构建失败；XcodeBuildMCP 也默认带这两个参数。

### 10. 耗时只算构建日志的顶层任务

`--timing` 读 `get log --type build`：根节点的 `duration` 是构建耗时，`subsections` 是各个任务，target 名从命令详情里的 `(in target 'X' from project 'Y')` 取。只统计顶层任务——批量编译下面还有逐文件的子节点，再算一遍就重复了。并行度是任务耗时总和除以构建耗时。不到 0.05 秒的任务与 target 不列：增量构建里这样的条目有几十个，全显示成 `0.0s`。

### 11. 每次运行存一份完整报告

运行结束时把 `--output json` 的报告写成 `<运行名>.json`，与 `.xcresult`、`.log` 放在一起。存下的报告总是带全部警告，算过耗时就带上耗时，另有 `signal` 字段，读回来能还原被信号终止的 `INTERRUPTED`。`report` 与 `compare` 只读这份文件，不重新构建；要 `--timing` 而存下的报告没有耗时时，现读结果包。

运行名是动作加 UTC 时间（`test-20261130T021500Z`），同一秒的第二次加 `-2`。`RunName` 能从三种扩展名的文件名里认出运行，清理时按运行整组删除，目录只留最近 10 次，别的文件不动。`latest~N` 按运行名排序往前数。

### 12. `compare` 默认找同动作、同 scheme 的上一次

不给较早的那次时，`SavedReports.previousReport(before:)` 从较新那次往前找第一份动作与 scheme 都相同的报告。直接取 `latest~1` 的话，先 build 再 test 时会拿 build 去比 test。错误和警告按消息加文件判断是不是同一条，不比行号：改了上面的代码，行号就会变。较新那次没跑测试时（例如编译失败），不把较早失败的测试算成「恢复通过」。

### 13. 不用 `catch where`

Swift 6.2（Xcode 26.6）编译类型化 throws 的 `catch … where …` 时编译器崩溃。`ActionRunner` 改成先 `catch` 再 `guard error.code == .commandFailed else { throw error }`，两个版本都能编。

### 14. 关键路径：依赖图读构建描述里的文本，按完成时间往回找

**依赖图不在构建服务的协议里，在磁盘上。** 普通构建时 `SWBBuildService` 不发依赖图，`DependencyGraphResponse` 只回应客户端主动发的请求，所以在 xcodebuild 与构建服务之间插转发程序（`SWBBUILDSERVICE_PATH`）也拿不到。但 Swift Build 生成构建描述时把它写成文本 `<DD>/Build/Intermediates.noindex/XCBuildData/<signature>.xcbuilddata/target-graph.txt`（swift-build 的 `BuildDescription.targetGraphPath`，内容来自 `TargetDependencyResolver.dependencyGraphDiagnostic`），xcodebuild 每次构建都在日志里印一行 `Build description path: …`，构建描述被复用时也印。`TargetGraph` 读这两样。

- **格式**：首行 `Target dependency graph (N targets)`；每个 target 一行 `Target 'X' in project 'Y'`，可能带 ` (no dependencies)` 等后缀；它的依赖各一行，以 `➜ ` 开头，里面第一个 `target 'Z' in project 'W'` 就是依赖（Explicit、Implicit via file / via options、transitive 几种都是）。文件末尾可能没有换行。
- **同名合并、自环丢掉**：同一个 target 为两个平台各配置一次时会列两遍，依赖合并。Xcode 26 里 package 的 product target 与 library target 同名同工程，图里出现「自己依赖自己」；构建日志也分不出这两个，只能合成一个 identity，自环丢掉。
- **旧构建描述会被清**：Swift Build 只留最近几份（`prior-build-descriptions.txt`），实测当天早些时候那次运行的目录已经没了。所以关键路径在运行结束时算好、存进报告；`report --timing` 只在存下的报告没有耗时时才现算。

**按完成时间往回找，不求图上最长路径。** Swift Build 让依赖方提前开工（扫描依赖、生成辅助文件），一个 target 的首个任务往往在它的依赖完成前很久就开始：XCOrganizer 的 `FrameworkToolbox` 在第一个任务开始后 0.8 秒开工、38.5 秒后才完成，大部分时间在等宏。把跨度相加会比整个构建还长，读不出构建实际在等谁。所以每个 target 只取「完成时间」（最后一个顶层任务结束），从最后完成的往回，每一步取依赖里最后完成的那个：

- **只看不晚于当前 target 完成的依赖**：依赖方可能只等依赖的模块，依赖的收尾任务（签名之类）比它还晚结束；不加这条，`+N` 会算成负数。
- **没干活的依赖看穿过去**；不在图里的 target（XCOrganizer 那次有一个 `OSToolboxdynamic-product`）不参加。
- **规划时间单独写**：构建日志根节点的 `startTime` 到第一个任务之间是规划，XCOrganizer 的全量构建有 14.7 秒。第一步从第一个任务算起，免得把规划记在某个 target 头上。
- **依赖它的 target 数**（`dependentCount`）代替 Tuist 文章里的「耗时 × 依赖数」瓶颈分：那个分数同样建立在跨度上。

## 模块结构

```text
Sources/
├── XcodeBuildCommandLine/
│   ├── Platform.swift, DestinationResolver.swift   --platform and choosing a destination
│   ├── ActionRequest.swift                         one build or test → BuildCommand
│   ├── ExecutableLocator.swift                     xcodebuild from PATH
│   ├── RunArtifactsLocation.swift                  run names, pruning, latest / latest~N / name / path
│   ├── ActionRunner.swift                          one run: announce, xcodebuild, result bundle, saved report
│   ├── ResultBundleReader.swift                    xcresulttool: build results, test summary, test tree, build log
│   ├── SourceLocation.swift                        sourceURL → file:line:column
│   ├── ActionReport.swift                          report, noise filter, text and JSON, saved JSON
│   ├── BuildTiming.swift                           --timing, including the critical path
│   ├── TargetGraph.swift                           target-graph.txt of a build description
│   ├── RunComparison.swift                         report and compare over saved reports
│   ├── ProjectQueries.swift                        schemes and app-path
│   └── FailureMessage.swift                        error lines of a failed query
└── SwiftXcodeBuildCommand/
    ├── SwiftXcodeBuild.swift                       @main, six subcommands
    ├── CommonOptions.swift                         shared options and exit statuses
    ├── ActionSubcommands.swift                     build, test
    ├── QuerySubcommands.swift                      schemes, app-path
    └── RunSubcommands.swift                        report, compare
```

## 与提案的差异

实现中的偏离都已写回提案的决策日志，这里只列调用方能看到的几处：

- 结果包的错误类型叫 `ResultIssue`，避开 `import Testing` 的 `Issue`。
- 日志回显是可注入的文件描述符（`logEchoDestination`），不是布尔开关；命令行仍是 `--verbose`。
- JSON 里的日志字段是 `logExcerpt`（区分错误行与最后几行），不是最初的 `logTail`。
- `compare` 的默认较早那次见上文第 12 条。

## 验证

- Xcode 27.2 与 26.6 下全部 206 个测试通过，两个版本都含 `SWIFT_XCODE_BUILD_TESTS_BUILD=1` 的真实构建与测试。结果包解码用两个版本录的夹具（`Tests/Fixtures/Outputs/Xcode-27.2`、`Xcode-26.6`）。
- 真实工程上实测过：一个 macOS app 的构建与 `app-path`，一个库的 iOS 模拟器构建与 914 个测试（与原始日志逐个核对一致），副本里制造的编译错误与失败测试，写错的 scheme，`--timing`、`report`、`compare`；关键路径在 XCOrganizer 的全量构建上实测（3437 个任务，链长 21 个 target）。与 XcodeBuildMCP 编同一工程，编译任务数相同。

## 已知降级

- 编译缓存命中率不做：结果包和构建描述里都没有，只有构建服务的协议里有（`BuildOperationEnded` 的 `metrics`）。
- 关键路径的 target 按「名字 + 工程」区分，Xcode 26 里同名的 product 与 library target 合成一个；名字里带 `' in project '` 的 target 会读错。
- 失败测试的位置按顺序对应，摘要与测试树的失败数不一致时，多出来的那几条没有位置。
- 这些规则之前存下的报告可能还带 `0.0s` 的耗时条目，`compare --timing` 会把它们当成一个 target 列出来。
- 不经构建槽位转发：报错路径映射回 worktree 不在本次范围。

## 后续工作

- 提案第 7 步：`queued-build` 与 hook、全局指令、`xcode-build-and-test` skill 换成本工具，三台机器安装后卸载 XcodeBuildMCP。
- 装到模拟器并启动（`build-and-run`）暂不做，需要时再提。

## 延伸阅读

- [命令行工具使用指南](../Guides/CommandLineTool.md)
- [xcodebuild 封装：实现说明](XcodeBuildWrapperImplementation.md)
