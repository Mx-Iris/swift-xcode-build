# 用命令行工具 swift-xcode-build 构建和测试

> 一条命令构建或测试一个 scheme，几行字说清哪里错了。
> 可执行 product：`swift-xcode-build`（target `SwiftXcodeBuildCommand`，逻辑在 `XcodeBuildCommandLine`）。
> 配套提案：[命令行工具 swift-xcode-build：替代 XcodeBuildMCP 的构建与测试入口](../Evolutions/0002-command-line-tool.md)；关键路径见 [`--timing` 加上关键路径](../Evolutions/0003-critical-path-timing.md)。

面向**调用方**（人和 agent）：怎么用、输出怎么读、退出状态是什么意思。用词见[术语表](../Glossary.md)。

## 安装

双击仓库根目录的 `Install swift-xcode-build.command`：它做一次 release 构建，把产物链接到 `~/.local/bin/swift-xcode-build`。经 ssh 在没人值守的机器上装，加 `--non-interactive`：

```bash
ssh <host> 'zsh -f "<repository>/Install swift-xcode-build.command" --non-interactive'
```

装有 `queued-build` 的机器上，这次构建也经它排队。

## 快速上手

```bash
swift-xcode-build build --workspace App.xcworkspace --scheme App --derived-data-path /path/to/DerivedData
swift-xcode-build test --scheme App --platform ios-simulator --derived-data-path /path/to/DerivedData
swift-xcode-build schemes --derived-data-path /path/to/DerivedData
swift-xcode-build app-path --scheme App --platform ios-simulator --derived-data-path /path/to/DerivedData
```

不给 `--workspace` / `--project` 时，xcodebuild 用当前目录里的那个（有 `Package.swift` 的目录按 workspace 打开）。`swift-xcode-build <子命令> --help` 列出全部选项。

## 子命令

| 子命令 | 做什么 | 主要选项 |
|---|---|---|
| `build` | 构建 scheme，报告错误和警告 | `--for-testing`（`build-for-testing`） |
| `test` | 测试 scheme，另报告测试计数和失败的测试 | `--only-testing`、`--skip-testing`（可重复）、`--test-plan`、`--without-building`、`--parallel-testing-workers` |
| `schemes` | 列出 scheme；工程另列 target 和 configuration | `--derived-data-path` |
| `app-path` | 打印构建出的 app 在哪 | 与 `build` 相同的工程、平台、configuration、产物目录选项 |
| `report [<运行>]` | 不重新构建，再打印一次某次运行的报告 | `--warnings`、`--timing`、`--output`、`--derived-data-path` |
| `compare [<较早> [<较新>]]` | 两次运行之间变了什么 | `--timing`、`--output`、`--derived-data-path` |

`build` 和 `test` 总是带上 `-skipPackagePluginValidation` 和 `-skipMacroValidation`：没人值守的构建回答不了 Xcode「信任并启用」的提示，依赖包里没被信任过的宏会让构建直接失败。只有 Xcode 默认设置里已经关了校验的机器（`IDESkipMacroFingerprintValidation`）不带也能编过，工具不依赖这一点。

`build` 和 `test` 共有：`--scheme`（必填）、`--configuration`（不给就用 scheme 的）、`--derived-data-path`、`--jobs`、`--warnings`、`--verbose`、`--timing`、`--output text|json`。`--` 之后的参数原样追加在 xcodebuild 命令行的最后；xcodebuild 对同一选项取最后一次，所以这里写的优先。

## 平台与选设备

`--platform` 取 `macos`（默认）、`mac-catalyst`、`ios`、`ios-simulator`、`tvos`、`tvos-simulator`、`watchos`、`watchos-simulator`、`visionos`、`visionos-simulator`。

| `--platform` | build 的 destination | test 的 destination |
|---|---|---|
| `macos` | `platform=macOS`，有 `--arch` 时加 `arch=` | 同左 |
| `mac-catalyst` | `platform=macOS,variant=Mac Catalyst` | 同左 |
| 真机平台 | 有 `--device` 用它，否则 `generic/platform=<平台>` | 必须给 `--device` |
| 模拟器平台 | `--simulator`，或自动挑一台 | 同左 |

- `--simulator` / `--device` 的值像 UDID（25 个字符以上、只有十六进制数字和连字符）时按 `id=` 选，否则按 `name=` 选；`--os` 只对模拟器有效，加 `OS=`。
- **模拟器没点名时自动挑**：查一次该 scheme 的 `-showdestinations`（用同一个 `--derived-data-path`），在该平台的具体模拟器里取系统版本最高的，同版本 iPhone 优先，再按 xcodebuild 列出的顺序取第一台。报告的状态行写明挑中的是哪台，并注明 `chosen automatically`。给了 `--os` 时只在这个版本里挑。
- **为什么 build 也挑具体的模拟器**：`generic/platform=iOS Simulator` 会把 arm64 和 x86_64 都编一遍（2026-11-30 在 Xcode 27.2 上实测，编译任务数翻倍）；具体的模拟器只编它自己的架构。
- **`app-path` 不挑模拟器**：同一平台的产物都在同一个目录里，没点名时用 generic destination，省掉一次查询。
- 给错组合（`--simulator` 配非模拟器平台、`--device` 配模拟器平台、`--os` 配非模拟器平台）是参数错误，退出状态 64。

## 产物目录、结果包和日志

- `--derived-data-path` 原样交给 `-derivedDataPath`。**不给就是 xcodebuild 的默认位置**——工具不内置任何机器上的路径约定，要隔离就显式传。
- 每次 `build` / `test` 都新建一个结果包，完整日志和报告存在旁边：`<产物目录>/Logs/swift-xcode-build/<action>-<UTC 时间>.xcresult`、同名 `.log` 与 `.json`，例如 `test-20261130T021500Z.xcresult`。同一秒的第二次运行名字后加 `-2`。
- 这个目录只保留最近 10 次运行；新运行开始前删掉更早的。只删符合这个命名的条目，别的文件不动。
- 没给 `--derived-data-path` 时，这个目录在 `$TMPDIR/swift-xcode-build/`。
- `schemes` 给了 `--derived-data-path` 时用 user default `IDECustomDerivedDataLocation` 隔离：`-list` 也会解析 package、写 DerivedData，但 xcodebuild 只在有 `-scheme` 时才接受 `-derivedDataPath`。

## 回看与对比：`report`、`compare`

每次 `build` / `test` 结束时把完整报告存成 `<运行名>.json`，与结果包、日志放在一起（警告总是全量，算过耗时就带上），随同一次运行一起清理。所以不必重新构建就能：

```bash
swift-xcode-build report --derived-data-path <目录>                     # 最近一次运行
swift-xcode-build report latest~1 --warnings --derived-data-path <目录>  # 前一次，逐条列警告
swift-xcode-build report test-20261130T021500Z --timing --output json --derived-data-path <目录>
swift-xcode-build compare --derived-data-path <目录>                    # 最近一次对比同动作、同 scheme 的上一次
swift-xcode-build compare build-20261130T020000Z latest --timing --derived-data-path <目录>
```

- **怎么指一次运行**：`latest`（默认）、`latest~N`（往前第 N 次，不分动作）、运行名，或该次运行任一文件（`.xcresult`、`.log`、`.json`）的路径——路径可以在别的目录里。运行所在的目录照 `build` 的规则由 `--derived-data-path` 决定，所以要传构建时用的那个。
- **`compare` 不给较早的那次时**，找较新那次之前、动作和 scheme 都相同的最近一次；找不到就报错并提示点名。
- **`compare` 怎么判断「同一条」**：错误和警告看消息加文件，不看行号（改代码后行号会挪）；测试看 `-only-testing` 写法的名字。较新那次没跑测试（例如编译失败）时，不说哪些测试「恢复通过」。
- **文本形式**：两次运行的名字与结果、耗时变化、错误数（`fixed:` / `new:`）、警告数（`new:` / `gone:`）、测试计数（`now failing:` / `now passing:`）；加 `--timing` 时再列前 10 个 target 的任务耗时变化，某一次没列到的写 `–`。
- **JSON 形式**：`schemaVersion`、`older` / `newer`（`run`、`action`、`scheme`、`succeeded`、`exitStatus`、`durationSeconds`）、`errors` / `warnings`（各有 `gone`、`new`）、`tests`（`nowFailing`、`nowPassing`）、`targets`（`name`、`olderSeconds`、`newerSeconds`）。
- **退出状态**：打印成功就是 0（`report` 不沿用那次运行的退出状态）；找不到运行或没有存下的报告是 1。

## 耗时：`--timing`

`build`、`test`、`report`、`compare` 都接受 `--timing`。数据来自结果包的构建日志（`xcrun xcresulttool get log --type build`）：每个任务的标题、开始时间、耗时，以及命令详情里的 `(in target 'X' from project 'Y')`；关键路径另读 Swift Build 写在构建描述里的依赖图（见下文）。不替换构建服务，也不解析 `.xcactivitylog`。

```text
timing: 1m23s building, 6m52s in 3429 tasks, 5.0× at once
critical path: 24 targets, done 1m22s into the build; the first task started at 14.7s
  +6.3s   SwiftSyntax600_Aggregation (swift-syntax), done at 21.0s, 59 targets wait on it
  +17.3s  SwiftSyntaxMacros_Aggregation (swift-syntax), done at 45.0s, 49 targets wait on it
  +6.8s   App (App), done at 1m22s
  14 more steps, 11.8s together
slowest targets:
  SFSymbols: 52.1s in 12 tasks, spanning 1m00s
slowest tasks:
  25.5s Compiling SFSymbols+SystemSymbolName.swift [SFSymbols]
```

- 第一行：构建耗时（日志根节点的时长）、所有任务耗时之和与任务数、平均同时跑几个任务（两者之比）。
- **target 按任务耗时之和排序**，附任务数和首尾跨度（从第一个任务开始到最后一个结束，包含等依赖的时间）。不属于任何 target 的任务（例如 `Build stat cache`）只算进第一行。
- 各列前 10 个；不到 0.05 秒的不列——增量构建里这样的任务有几十个。
- 只统计日志顶层的任务，批量编译下面逐文件的子节点不重复计。
- 读不到构建日志时加一行 `note: no timing: …`，不改退出状态。
- 编译缓存的命中数不报：结果包和构建描述里都没有。

### 关键路径

构建实际在等的那一串 target。从最后完成的 target 出发，每一步在它的依赖里找最后完成的那个，直到再没有干过活的依赖：

- **只看比它先完成的依赖**：依赖方可能只等依赖的模块，依赖的收尾任务（签名之类）比它还晚结束，那不是它在等的。
- **没干活的依赖看穿过去**：依赖本次全是最新的，就看它的依赖。
- **每一行**：`+N` 是这一步让构建多等的时间——它的完成时间减去链上前一步的完成时间，第一步从第一个任务开始算；`done at` 是它在构建开始后第几秒完成；`N targets wait on it` 是本次干过活的 target 里有多少直接或间接依赖它，为 0 时不写。
- **第一行**写链有几个 target、最后一个在第几秒完成，以及第一个任务在第几秒开始——在那之前是规划（解析工程、生成构建描述），大工程能有十几秒。有的构建把规划也记成任务（`Create build description` 等），第一个任务随构建开始，这半句就不写。
- **只列多等最久的 10 步**，按链上的先后排；不到 0.05 秒的不列；其余合成一行 `N more steps, X together`。
- **target 按「名字 + 工程」区分**。Xcode 26 里 package 的 product target 与 library target 同名，两者合成一个。
- **依赖图从哪来**：运行日志里有一行 `Build description path: <DD>/Build/Intermediates.noindex/XCBuildData/<signature>.xcbuilddata`，那个目录下的 `target-graph.txt` 就是 Swift Build 写的依赖图。读不到时（日志里没有这一行、目录已被 Swift Build 清掉、格式不认得）加一行 `note: no critical path: …`，其余耗时照常。
- **在运行结束时算好、存进报告**：Swift Build 只留最近几份构建描述，事后补算可能已经读不到。`report --timing` 读存下的；存下的报告没有耗时时才现算，同样可能加那行 note。
- `compare` 不比较关键路径。

## 报告

默认打印几行文本：

```text
** TEST FAILED ** exit 65 · 1m12s · App · Debug · iPhone 17 Pro (iOS 27.2), chosen automatically
error: Sources/LoginView.swift:42:17: Cannot find 'session' in scope [App]
warnings: 2 (pass --warnings to list them)
tests: 120 passed, 2 failed, 3 skipped
failed: AppTests/LoginTests/testInvalidPassword(): Tests/LoginTests.swift:44: XCTAssertEqual failed
result: /DerivedData/Logs/swift-xcode-build/test-20261130T021500Z.xcresult
log: /DerivedData/Logs/swift-xcode-build/test-20261130T021500Z.log
```

- **状态行**用 xcodebuild 自己的叫法：`BUILD`、`TEST BUILD`（build-for-testing）、`TEST`、`TEST EXECUTE`（test-without-building），结果是 `SUCCEEDED`、`FAILED` 或 `INTERRUPTED`（被信号终止）。退出状态非 0 时写出来。
- **开跑时先报一行**：选好设备、分配好日志之后，往 stderr 写一行 `swift-xcode-build: test App on iPhone 17 (iOS 27.0), chosen automatically; log: <日志路径>`，等结果的人可以先去看日志。报告本身照旧写在 stdout。
- **错误和警告来自结果包**（`xcrun xcresulttool get build-results`），不解析日志文本。位置是编译器打印的那种从 1 开始的行列号；结果包里记的是从 0 开始的，工具已经换算。路径在当前目录之内时显示相对路径。
- **去掉重复和没用的条目**：完全相同的条目只报一次；宏展开临时文件（`swift-generated-sources/@__swiftmacro_…`）里的条目，在宏的调用处也报了同样的消息时只留调用处那条；xcodebuild 的占位错误（`xcodebuild encountered an error (N)`），以及有别的错误时的 `Testing cancelled because the build failed.`，都不列。警告数按去重之后算。
- **警告默认只给个数**，`--warnings` 才逐条列出（静态分析的警告也算在内）。增量构建只报这次重新编译的文件里的警告，没改动的文件的警告不会再出现，警告数因此会比全量构建少——这是 xcodebuild 本身的行为。
- **测试计数和失败的测试来自** `xcrun xcresulttool get test-results summary`，swift-testing 和 XCTest 都在里面。测试因为编译失败没跑起来时，xcresulttool 照样给出全是 0 的计数，报告不写 `tests:` 这一行，只列编译错误（包括 xcodebuild 的 `Testing cancelled because the build failed.`）。失败的测试按 `-only-testing` 能用的写法列出（`Target/Class/test()` 或 `Target/test()`），可以直接拿去重跑。有失败时另读一次 `get test-results tests` 的测试树，给每条失败补上断言所在的文件和行号：Xcode 27 给完整路径；Xcode 26 只在失败信息前面写文件名（`FailingTests.swift:6: …`），报告里就只有文件名。读不到测试树时照常列失败，只是没有位置。
- **没有别的能解释失败时，打印日志里的错误行**：xcodebuild 没写结果包（例如用法错误），或者结果包里只有占位错误（例如 scheme 名写错）。日志里含 `error:` 的行（最多 20 行，例如 `xcodebuild: error: The workspace named "App" does not contain a scheme named "Nope".`）列在 `errors in the log:` 下；一行都没有时退回日志最后 30 行非空行，列在 `last lines of the log:` 下。`note:` 行说明结果包缺失或读不出来。
- `--verbose` 让 xcodebuild 的日志在运行时同时写到 stderr；报告照旧写在 stdout。

### JSON

`--output json` 打印一个对象，字段总是全部存在，没有的值写 `null`：

| 字段 | 内容 |
|---|---|
| `schemaVersion` | 目前是 1。字段有任何变化就升版本 |
| `action` | `build`、`build-for-testing`、`test`、`test-without-building` |
| `succeeded`、`exitStatus`、`durationSeconds` | 结果、退出状态、耗时（秒，一位小数） |
| `scheme`、`configuration` | `configuration` 没给时为 `null` |
| `destination` | `specifier`（传给 `-destination` 的值）、`name`、`chosenAutomatically` |
| `errors`、`warnings` | 每条 `message`、`file`（绝对路径）、`line`、`column`、`target`；`warnings` 只在 `--warnings` 时有内容 |
| `warningCount` | 警告总数，总是给 |
| `tests` | `total`、`passed`、`failed`、`skipped`、`expectedFailures`、`failures`（每条 `test`、`message`、`file`、`line`，没有位置时后两项为 `null`）；build 时、以及测试因编译失败没跑时为 `null` |
| `resultBundlePath`、`logPath` | 没有结果包时 `resultBundlePath` 为 `null` |
| `logExcerpt` | 没有时为 `null`；有时是 `{"kind": "errorLines" 或 "lastLines", "lines": [...]}`，同文本报告里的日志摘录 |
| `signal` | 被信号终止时的信号编号，否则 `null` |
| `timing` | 没要 `--timing` 时为 `null`；有时是 `buildSeconds`、`taskSeconds`、`taskCount`、`parallelism`、`slowestTargets`（每项 `name`、`taskSeconds`、`taskCount`、`spanSeconds`）、`slowestTasks`（每项 `title`、`target`、`seconds`）、`criticalPath`，秒数保留两位小数 |
| `timing.criticalPath` | 读不到依赖图时为 `null`；有时是 `targetCount`、`startSeconds`（第一个任务开始）、`endSeconds`（最后一个 target 完成）、`steps`（每项 `target`、`project`、`delaySeconds`、`endSeconds`、`dependentCount`）、`omittedStepCount`、`omittedSeconds`；时间都从构建开始算 |
| `notices` | 同文本报告里的 `note:` 行 |

`schemes --output json` 打印 `name`、`kind`（`project` 或 `workspace`）、`schemes`，工程另有 `targets`、`configurations`；`app-path --output json` 打印 `{"target", "path"}` 的数组。

## 退出状态

| 状态 | 什么时候 |
|---|---|
| xcodebuild 的退出状态 | `build`、`test` 跑完了（成功是 0；构建或测试失败通常是 65；用法错误 64） |
| 128 + 信号编号 | xcodebuild 被信号终止，与 shell 的写法一致 |
| 64 | 本工具的参数错误 |
| 1 | `app-path` 的 scheme 不构建任何 app；`report` / `compare` 找不到运行或没有存下的报告 |
| 查询失败时 xcodebuild 的退出状态 | `schemes`、`app-path`、自动挑模拟器时的查询失败 |
| 70 | 工具自身失败：启动不了 xcodebuild、没有可挑的模拟器、写不了产物目录等 |

`schemes`、`app-path` 等查询失败时，stderr 上只印 xcodebuild 自己的 `error:` 行（例如 `xcodebuild: error: The directory … does not contain an Xcode project, workspace or package.`）；没有这种行时才印完整的错误。

结果包读不出来**不改变**退出状态，只在报告里加一行 `note:`。所以判断成败看退出状态就够了，不用解析报告。

## 和构建队列、Xcode 选择的关系

- **限核**：`--jobs` 渲染成 `-jobs`，`--parallel-testing-workers` 渲染成 `-maximum-parallel-testing-workers`，供 `queued-build` 之类的包装脚本补上。
- **用哪个 xcodebuild**：工具按 `PATH` 找第一个可执行的 `xcodebuild`，找不到用 `/usr/bin/xcodebuild`。所以排在 `PATH` 前面的包装脚本（例如构建槽位的替身）能接管它。
- **用哪个 Xcode**：照常由 `DEVELOPER_DIR` 或 `xcode-select` 决定；读结果包的 `xcrun xcresulttool` 也跟着它。

## 已知限制

- 不做装到模拟器并启动、启动 macOS app。需要时用 `xcrun simctl install` / `xcrun simctl launch` 或 `open`。
- 不做会话默认值或项目配置文件，每次都写全参数。
- Xcode 26 下失败测试的位置只有文件名，没有目录。
- 构建槽位的替身接管 xcodebuild 后，结果包里的路径是槽位副本的路径，工具不会映射回 worktree。

## 如何验证的

- 单元测试用录下的 xcodebuild 与 xcresulttool 输出（Xcode 27.2 与 26.6 各一套，在 `Tests/Fixtures/Outputs/` 下），以及假的 xcodebuild / xcrun 脚本，覆盖选设备、参数渲染、产物命名与清理、日志、退出状态、报告的两种形式、`schemes` 与 `app-path`。
- `SWIFT_XCODE_BUILD_TESTS_BUILD=1` 时另对夹具 package 真跑四次：编译错误的位置与退出状态、swift-testing 与 XCTest 混合的失败测试、自动挑模拟器且只编一种架构、`--timing` 读到构建自己的依赖图并给出关键路径。
- 全部测试在 Xcode 27.2 与 26.6 下各跑过一遍。
