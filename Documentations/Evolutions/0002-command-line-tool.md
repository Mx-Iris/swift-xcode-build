# 0002 - 命令行工具 swift-xcode-build：替代 XcodeBuildMCP 的构建与测试入口

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-11-30
- **最后更新**: 2026-11-30
- **所属愿景**: 无
- **关联提案**: [0001 xcodebuild 的 Swift 封装：初始设计](0001-xcodebuild-wrapper-initial-design.md)（本提案只用它的公开 API，不改它）
- **实现分支 / PR**: `feature/command-line-tool`（已合进 `main` 并删除）
- **配套文档**: [使用指南](../Guides/CommandLineTool.md)、[实现说明](../Internal/CommandLineToolImplementation.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

在本包里新增一个可执行 product `swift-xcode-build`，用 `XcodeBuild` 模块驱动 xcodebuild，替代 agent 目前当作第一级构建工具的 XcodeBuildMCP CLI。第一版只做实际用得到的四个子命令：`build`、`test`、`schemes`、`app-path`；第二批追加了耗时分析 `--timing`、回看某次运行的 `report` 和对比两次运行的 `compare`。一个 `--platform` 选项覆盖 macOS、Mac Catalyst、各平台真机与模拟器；模拟器没点名时自动挑一台。每次 `build` / `test` 都把结果包（`.xcresult`）和完整日志存到 DerivedData 下，再用 Xcode 自带的 `xcresulttool` 读出错误、警告和失败的测试，打印一份精简报告（可选 JSON），并以 xcodebuild 自己的退出状态退出。产物目录、构建队列这些机器上的约定不写进工具：目录由调用方用参数给，排队与限核仍由 `queued-build` 负责。落地后同步改 `queued-build` 与它的 hook、全局 agent 指令和 `xcode-build-and-test` skill，三台机器装上新工具、卸掉 XcodeBuildMCP。

## 动机

**上游改名，原地不动和升级都要付代价。** XcodeBuildMCP 在 2.7.1（2026-09-23）改名为 MobileBuildMCP：命令变成 `mobilebuildmcp`，环境变量前缀、项目配置目录（`.mobilebuildmcp/config.yaml`）、状态目录（`~/Library/Developer/MobileBuildMCP`）、Homebrew formula 全部换名（上游 `CHANGELOG.md` 的 2.7.1 一节）。本机还是 2.7.0（`/opt/homebrew/bin/xcodebuildmcp`，tap `getsentry/xcodebuildmcp`）。不升级就再也收不到修复；升级则 `queued-build` 的限核与 hook、全局指令、两个 skill 都要跟着改名。

**实际只用到它很小的一部分。** 统计 `~/.claude/projects/` 下 95 个项目目录的对话记录（约 13 GB），agent 发出的 `xcodebuildmcp <workflow> <tool>` 调用：

| 调用 | 次数 |
|---|---|
| `macos build` | 245 |
| `simulator build` | 154 |
| `macos test` | 134 |
| `macos list-schemes` / `simulator list-schemes` | 15 |
| `device build` | 14 |
| `simulator get-app-path` / `macos get-app-path` | 12 |
| `simulator test` | 10 |
| `simulator build-and-run` | 8 |
| `swift-package build` / `test` | 7 |
| `debugging attach` | 2 |
| UI automation、scaffolding、logging 等 | 0（只有 `--help`） |

九成调用是 macOS 与模拟器上的 build、test。UI 自动化已由 `sim-use` 取代，调试由 `llmdb` 取代，SwiftPM 项目按规定直接用 `swift build` / `swift test`。为这几个子命令装一个 217 MB、10,872 个文件的 Node 应用（`brew info xcodebuildmcp`）并跟着它的改名走，不划算。

**现有的第二级方案也有缺口。** `xcodebuild | xcsift` 的摘要曾把失败的 swift-testing 测试报成通过（xcsift 1.0.21），xcsift 自身退出码恒为 0，agent 必须记得用 `${PIPESTATUS[0]}`（`xcode-build-and-test` skill「测试结果：只认原始退出码」一节）。新工具直接以 xcodebuild 的退出状态退出，测试结果读 Apple 自己的结果包，这两个坑一起消失。

**本库已经具备底层能力。** `XcodeBuild` 模块把 xcodebuild 的用法封装成类型化的命令值，参数渲染、destination、查询结果解码、流式日志、取消都已实现并在 Xcode 27.2 与 26.6 上测过（0001）。缺的只是命令行外壳和结果汇报。

## 前期调研

- **上游改名的范围**：MobileBuildMCP `CHANGELOG.md` 的 2.7.1 一节（`gh api repos/getsentry/MobileBuildMCP/contents/CHANGELOG.md`）。新 formula `getsentry/xcodebuildmcp/mobilebuildmcp` 2.7.1，测试断言 `mobilebuildmcp --help`。
- **queued-build 对 XcodeBuildMCP 的特殊处理**（iCloud `Repositories/Scripts/queued-build.sh`）：
  - 限核：`xcodebuildmcp <workflow> build|build-and-run|test` 追加 `--json '{"extraArgs":["-jobs","N",…]}'`，`swift-package` workflow 无法限核（约第 207–215 行）。
  - hook：`startsBuild` 把 `xcodebuildmcp` 第二个参数为 `build|build-and-run|test` 的命令判为构建（约第 237–241 行）。
  - 构建槽位（build-slot）不转发 `xcodebuildmcp`（swift-build-slot `Documentations/Guides/CommandLineUsage.md:112`）。
- **本库可直接用的 API**：
  - `XcodeBuildTool`（`Sources/XcodeBuild/Execution/XcodeBuildTool.swift`）：`executablePath` 默认 `/usr/bin/xcodebuild` 绝对路径；`run(_:body:)` 逐行交出合并后的 stdout/stderr；任务取消时依次发 `SIGINT`、`SIGTERM`、`SIGKILL`。
  - `BuildCommand`（`Sources/XcodeBuild/Commands/BuildCommand.swift`）：actions、container、scheme、configuration、destinations、`derivedDataPath`、`resultBundlePath`（第 66–70 行，路径已存在时 xcodebuild 报错）、`testing.onlyTesting` 等、`additionalArguments`。
  - `ListCommand`、`ShowBuildSettingsCommand`、`ShowDestinationsCommand`（`Sources/XcodeBuild/Commands/ProjectQueries.swift`），后两者支持 `derivedDataPath`；`DestinationSpecifier` 的 `.macOS(architecture:variant:)`、`.simulator(…)`、`.device(…)`、`.generic(_:)`（`Sources/XcodeBuild/Options/DestinationSpecifier.swift`）。
  - `XcodeBuildError.outputTail` / `XcodeBuildCompletion.outputTail`：动作命令保留最后 50 行日志。
  - 已知限制：日志不解析成错误、警告、测试结果（`Documentations/Guides/RunningXcodeBuild.md`「已知限制」）。所以结构化结果要另找来源。
- **xcresulttool 的结构化输出**（Xcode 27.2，27B52 实测）：
  - `xcrun xcresulttool get build-results --path <bundle> --compact`：`BuildResults` 含 `status`、`errorCount`、`warningCount`、`analyzerWarningCount`，以及 `errors`、`warnings`、`analyzerWarnings` 三个 `Issue` 数组（`--schema` 输出）。
  - `xcrun xcresulttool get test-results summary --path <bundle> --compact`：含 `result`、`passedTests`、`failedTests`、`skippedTests`、`expectedFailures`、`totalTestCount`、`testFailures`、`devicesAndConfigurations`。用 FormMaster 的一份真实 UI 测试结果包验证过。
  - 只做 build 而不带 `-resultBundlePath` 时，DerivedData 的 `Logs/Build` 下不生成结果包（本机 agent 目录里一份都没有）；test 会写进 `Logs/Test`。所以 build 必须显式给 `-resultBundlePath`。
  - **实测（2026-11-30，Xcode 27.2 与 26.6）**：`Issue.sourceURL` 是带 `#…&StartingColumnNumber=4&StartingLineNumber=2…` 片段的 file URL，行列号从 0 开始——编译器打印 `Broken.swift:3:5` 的同一个错误，结果包记成行 2、列 4；消息首字母大写（`Cannot find …`）。test 动作的结果包也能用 `get build-results` 读出构建部分。swift-testing 与 XCTest 混合的 target 里，`test-results summary` 计数正确（1 通过、2 失败），失败条目有 `testIdentifierString`（`failsOnPurpose()`、`LegacyTests/testFailsToo()`）但没有源码位置。两个版本的字段一致。
  - **实测**：xcodebuild 在构建开始前就失败时（例如 scheme 名写错，退出 65），照样写结果包，但里面只有一条 `issueType` 为 `Uncategorized`、消息为 `xcodebuild encountered an error (65)` 的占位错误，真正的原因只在日志里。
- **xcodebuild 查询也写 DerivedData**（记忆 `xcodebuild-derived-data-redirect`，2026-10-17 在 27.2 与 26.6 实测）：`-list`、`-showBuildSettings`、`-showdestinations` 会解析 package、写默认 DerivedData；`-derivedDataPath` 必须配 `-scheme`，没有 scheme 的 `-list` 改用 user default `-IDECustomDerivedDataLocation=<目录>` 隔离。
- **build-slot 的拦截方式**（swift-build-slot `Sources/BuildSlot/Invocation/BuildInvocation.swift`、`Sources/BuildSlot/Shims/XcodebuildShim.swift`）：第一个词不带 `/` 又不是 `xcodebuild` / `swift` 的命令按「不支持」原地运行；带路径的按脚本放进槽位跑，只有经 `PATH` 找到的 `xcodebuild` 会被替身接管，并设 `BUILD_SLOT_DIRECTORY`、`BUILD_SLOT_WORKTREE` 环境变量。写死 `/usr/bin/xcodebuild` 的调用拦不住。
- **模拟器的 generic destination 会多编一套架构（实测，Xcode 27.2）**：同一个夹具 package，`generic/platform=iOS Simulator` 编了 13 个 arm64 与 13 个 x86_64 的编译任务，自动挑的具体模拟器只有 13 个 arm64。因此模拟器的 build 也挑一台具体的模拟器。
- **Foundation 解析符号链接会去掉 `/private`（实测）**：`URL.resolvingSymlinksInPath()` 把 `/private/tmp/…`、`/private/var/…` 归一成 `/tmp/…`、`/var/…`。xcresulttool 写的是 `/private/tmp/…`，所以显示相对路径时两边都先归一再比较。
- **Swift 6.2（Xcode 26.6）编译器崩溃（实测）**：对类型化 throws 写 `catch where error.code == …`，SIL 所有权检查报 `Found outside of lifetime use?!` 并崩溃；Xcode 27.2 的编译器正常。改成 `catch { guard … else { throw error } }` 即可。
- **XcodeBuildMCP 的项目配置**：RuntimeViewer 提交了 `.xcodebuildmcp/config.yaml`（会话默认值：workspace `RuntimeViewer.xcworkspace`、scheme `RuntimeViewer macOS`、平台 macOS）。这是本机唯一一处（`find /Volumes/Repositories/Private -maxdepth 7 -name .xcodebuildmcp`）。
- **前人做法**：XcodeBuildMCP 自己的 build / test 工具也是「跑 xcodebuild、汇总诊断」两步，并在 2.7.0 起给出带 schema 版本号的结构化结果（上游 2.7.0 的 Breaking 一节）。本提案沿用这个形状，但诊断来源改为结果包。

## 提议方案

### 包里多一个可执行 product

- `Package.swift` 新增 product `.executable(name: "swift-xcode-build", targets: ["SwiftXcodeBuildCommand"])`，新增依赖 `swift-argument-parser`（`from: "1.8.2"`，与 swift-build-slot 一致）。
- 两个新 target，仿 swift-build-slot 的分法：
  - `XcodeBuildCommandLine`：全部逻辑（拼请求、选设备、跑 xcodebuild、读结果包、渲染报告）。是 target 不是 product，测试能直接访问，外部看不到。
  - `SwiftXcodeBuildCommand`：`@main` 的 `AsyncParsableCommand`，只负责参数解析和退出状态。名字避开库里已有的 `XcodeBuildCommand` 协议。
- 原有的 `XcodeBuild` 模块**公开 API 不变**。工具在自己这一层经 `PATH` 找 `xcodebuild` 并设给 `executablePath`，不改库的默认值。
- 测试用的假 xcodebuild（`Tests/XcodeBuildTests/Support/FakeXcodeBuild.swift`）移进新的 `TestingSupport` target，供新旧测试 target 共用。

### 四个子命令

```text
swift-xcode-build build    [--platform <platform>] [--workspace <path> | --project <path>] --scheme <name>
                           [--configuration <name>] [--simulator <name-or-udid>] [--device <name-or-udid>]
                           [--os <version>] [--arch <architecture>] [--derived-data-path <path>]
                           [--for-testing] [--jobs <count>] [--warnings] [--output text|json] [--verbose]
                           [-- <xcodebuild arguments>...]
swift-xcode-build test     <the build options above, without --for-testing>
                           [--only-testing <identifier>]... [--skip-testing <identifier>]... [--test-plan <name>]
                           [--without-building] [--parallel-testing-workers <count>]
swift-xcode-build schemes  [--workspace <path> | --project <path>] [--derived-data-path <path>] [--output text|json]
swift-xcode-build app-path [--platform <platform>] [--workspace <path> | --project <path>] --scheme <name>
                           [--configuration <name>] [--simulator <name-or-udid>] [--derived-data-path <path>]
                           [--output text|json]
```

- **`--platform`**：`macos`（默认）、`mac-catalyst`、`ios`、`ios-simulator`、`tvos`、`tvos-simulator`、`watchos`、`watchos-simulator`、`visionos`、`visionos-simulator`。真机平台 build 用 `generic/platform=<平台>`；test 必须给 `--device`。
- **模拟器没点名时自动挑**：跑一次 `xcodebuild -showdestinations -scheme <scheme>`（带同一个 `-derivedDataPath`），在该平台的具体模拟器里取系统版本最高的，同版本 iPhone 优先于 iPad，再按 xcodebuild 列出的顺序取第一台；报告里写出挑中的是哪台。`--simulator` 的值形如 UDID 时按 `id=` 选，否则按 `name=` 选，可配 `--os`。
- **产物目录**：`--derived-data-path` 原样交给 `-derivedDataPath`。不给就用 xcodebuild 的默认位置——工具不内置任何机器上的约定。agent 仍按全局规则显式传 agent 专属目录。
- **结果包和日志**：每次 `build` / `test` 分配 `<DerivedData>/Logs/swift-xcode-build/<action>-<UTC 时间戳>.xcresult`，完整日志同名 `.log` 存在旁边。只保留最近 10 次的结果包与日志；没给 `--derived-data-path` 时放在 `$TMPDIR/swift-xcode-build/`。
- **报告**：默认打印精简文本——状态行、错误（`文件:行:列: 消息 [target]`）、警告数（`--warnings` 才逐条列出）、测试计数和失败的测试、结果包与日志路径。`--output json` 打印同一份内容的 JSON（带 `schemaVersion`）。`--verbose` 把原始日志同时实时写到 stderr。
- **没有别的能解释失败时**——xcodebuild 没写结果包（用法错误等），或结果包里只有 `xcodebuild encountered an error (N)` 这条占位错误（scheme 名写错等）——报告列出日志里含 `error:` 的行（最多 20 行），一行都没有时退回日志最后 30 行非空行。
- **跳过插件与宏的校验**：`build` / `test` 总是带 `-skipPackagePluginValidation` 与 `-skipMacroValidation`（2026-11-30 实测后加上，见决策日志）。
- **退出状态**：xcodebuild 正常退出时原样沿用它的退出状态；被信号终止时用 128 + 信号编号；工具自己的参数错误为 64；启动不了 xcodebuild 等工具内部失败为 70。结果包读不出来不改变退出状态，只在报告里加一行提示。
- **限核**：`--jobs` 渲染成 `-jobs`，`--parallel-testing-workers` 渲染成 `-maximum-parallel-testing-workers`。`queued-build` 在受限机器上给 `build` / `test` 补这两个选项。`--` 之后的参数原样追加在最后，xcodebuild 对同一选项取最后一次，所以显式写的优先。
- **`schemes`**：`ListCommand`。给了 `--derived-data-path` 时用 `-IDECustomDerivedDataLocation=` 隔离（`-list` 不能配 `-derivedDataPath`）。输出 scheme 列表；对工程另列 target 与 configuration。
- **`app-path`**：用与 build 相同的 destination、configuration 和 DerivedData 跑 `-showBuildSettings`，取 `PRODUCT_TYPE` 为 application（含 watch app 等变体）的 target，打印 `TARGET_BUILD_DIR/FULL_PRODUCT_NAME`。有多个就每行一个，前面加 target 名。

### 机器上的配套改动（仓库外，第 7 步）

- `queued-build.sh`：限核与 hook 认 `swift-xcode-build build|test`，`schemes`、`app-path`、`--help` 放行；公司那台的大工程照样拒绝（退出码 77）；删掉 `xcodebuildmcp` 的两处分支。
- 全局指令 `Shared.md`：第一级回退改为 `swift-xcode-build`，`queued-build` 示例与 `sim-use` 一句里的 XcodeBuildMCP 同步改；改完 `RenderAgentInstructions.sh render` 再 `check`。
- `xcode-build-and-test` skill：第一级改为新工具，用法放进 `references/swift-xcode-build-cli.md`；隔离表、限核表同步。删掉本地 skill `xcodebuildmcp-cli`（Claude 与 Codex 两份），以及 `mirror-config.sh`、`maintain-agent-config` skill、`Codex.md` 里为它设的例外。`tart-macos-xcode-vm` skill 里的 XcodeBuildMCP 提法换成通用的宿主机构建命令。
- 三台机器（两台 Mac Studio、MacBook）运行 `Install swift-xcode-build.command`，之后 `brew uninstall xcodebuildmcp && brew untap getsentry/xcodebuildmcp`。

### 第二批：耗时分析、补看与对比（2026-11-30 追加）

用户读了 Tuist 的文章《Teaching AI to Read Xcode Builds》后批准追加三项。文章的主路线是替换构建服务、截获 `SWBBuildService` 的 MessagePack 消息；本方案不走那条路，数据全部来自结果包：`xcrun xcresulttool get log --type build` 给出构建里每个任务的标题、开始时间、耗时、`TaskMetrics` 附件（`wcDuration`、`utime`、`stime`、`maxRSS`），以及命令详情里的 `(in target 'X' from project 'Y')`。Xcode 27.2 与 26.6 都有（实测夹具 package 一次构建 49 / 43 个任务）。

- **`--timing`**（`build`、`test`、`report`、`compare` 都接受）：报告末尾加耗时一节——构建耗时（日志根节点的 `duration`）、任务耗时总和、并行度（两者之比）、按任务耗时总和排序的前 10 个 target（附任务数与首尾跨度）、前 10 个最慢的任务（附所属 target）。只统计日志的顶层任务，批量编译下面的逐文件子节点不重复计。读不到日志时加一行 `note:`，不改退出状态。
- **每次运行把完整报告存下来**：`<运行名>.json`，与 `.xcresult`、`.log` 放在一起，内容就是 `--output json` 的报告（警告总是全量，算过耗时就带上），随同一次运行一起清理。JSON 多一个字段 `signal`（被信号终止时的信号编号，否则 `null`），读回来能还原 `INTERRUPTED`。
- **`report [<运行>]`**：不重新构建，重新打印某次运行的报告，可加 `--warnings`、`--timing`、`--output json`。`<运行>` 是 `latest`（默认）、`latest~N`（往前第 N 次）、运行名（`test-20261130T021500Z`），或该次运行任一文件的路径；运行目录照 `build` 的规则由 `--derived-data-path` 定。存下的报告没有耗时而要 `--timing` 时，现读结果包。成功打印就退出 0。
- **`compare [<较早> [<较新>]]`**：较新的默认 `latest`；不给较早的那次时，取较新那次之前同动作、同 scheme 的最近一次（不是简单的 `latest~1`，免得拿 build 去比 test），找不到就报错退出 1。列出状态与耗时的变化、修好的与新出现的错误、新增与消失的警告（按消息加文件判断同一条，行号会变所以不算）、新失败与恢复通过的测试；加 `--timing` 时另列前 10 个 target 的任务耗时变化。文本与 JSON 两种形式。

### 非目标

- 不做装到模拟器并启动、启动 macOS app（`build-and-run`、`launch`）。第一版不做，需要时用 `xcrun simctl install` / `launch` 或 `open`。
- 不做 UI 自动化、截图、日志采集、调试器、项目脚手架，这些已由 `sim-use`、`llmdb` 等取代。
- 不做 MCP server 模式。
- 不做会话默认值或项目配置文件（XcodeBuildMCP 的 `session-defaults`、`.xcodebuildmcp/config.yaml`）；每次调用都写全参数。
- 不包装 SwiftPM 的 `swift build` / `swift test`。
- 不经构建槽位转发（与现在的 XcodeBuildMCP 一样）。工具经 `PATH` 找 `xcodebuild`，为日后转发留了路，但从槽位副本映射回 worktree 路径不在本次范围。
- 不做 clean、purge、archive、export。
- 不改 `XcodeBuild` 模块的公开 API，结果包的模型不公开。
- 不删 RuntimeViewer 提交的 `.xcodebuildmcp/config.yaml`，那是 RuntimeViewer 仓库自己的改动。
- 不打 tag、不发版。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` | 修改 | 加 executable product `swift-xcode-build`；加 `XcodeBuildCommandLine`、`SwiftXcodeBuildCommand`、`TestingSupport` 三个 target 和两个测试 target；加 swift-argument-parser 依赖 | 命令行入口与测试 | 1 |
| `Sources/SwiftXcodeBuildCommand/SwiftXcodeBuild.swift` · `SwiftXcodeBuild` | 新增 | `@main` 根命令，挂六个子命令（第 8 步加了 `report`、`compare`），`--version` | 入口 | 1、8 |
| `Sources/SwiftXcodeBuildCommand/CommonOptions.swift` · `ContainerOptions`、`DestinationOptions`、`ReportOptions` | 新增 | 子命令共用的 `ParsableArguments` 选项组与校验（`--workspace` 与 `--project` 互斥等） | 四个子命令共用 | 1、2 |
| `Sources/SwiftXcodeBuildCommand/ActionSubcommands.swift` · `BuildSubcommand`、`TestSubcommand` | 新增 | 选项 → `ActionRequest`，交给 `ActionRunner`，按结果退出 | build / test | 2、3 |
| `Sources/SwiftXcodeBuildCommand/QuerySubcommands.swift` · `SchemesSubcommand`、`AppPathSubcommand` | 新增 | 选项 → 查询，打印结果 | schemes / app-path | 5 |
| `Sources/XcodeBuildCommandLine/Platform.swift` · `Platform` | 新增 | `--platform` 的十个取值，对应 `DestinationPlatform`、是否模拟器、是否真机 | 一个选项覆盖全部平台 | 2 |
| `Sources/XcodeBuildCommandLine/DestinationResolver.swift` · `DestinationResolver`、`DestinationRequest` | 新增 | 由平台、`--simulator` / `--device` / `--os` / `--arch` 得出 `DestinationSpecifier`；模拟器没点名时查 `-showdestinations` 自动挑 | 选设备 | 2 |
| `Sources/XcodeBuildCommandLine/ActionRequest.swift` · `ActionRequest`、`ActionKind` | 新增 | 一次 build / test 的全部输入，`makeBuildCommand(destination:resultBundlePath:)` 渲染成 `BuildCommand` | 参数渲染可单测 | 2 |
| `Sources/XcodeBuildCommandLine/ExecutableLocator.swift` · `ExecutableLocator` | 新增 | 在 `PATH` 里找 `xcodebuild`，找不到用 `/usr/bin/xcodebuild` | 让构建槽位的替身日后拦得住 | 3 |
| `Sources/XcodeBuildCommandLine/RunArtifactsLocation.swift` · `RunArtifactsLocation` | 新增 | 分配结果包与日志路径、清理到最近 10 次 | 结果包必须每次新建 | 3 |
| `Sources/XcodeBuildCommandLine/ActionRunner.swift` · `ActionRunner`、`ActionOutcome` | 新增 | `perform` 串起一次运行（选设备、开跑时往 stderr 报一行目标设备与日志路径、分配产物、跑 xcodebuild、读结果包、决定是否附日志摘录）；`run` 跑 xcodebuild、日志写文件、回显到 `logEchoDestination`、收集退出状态与耗时 | 执行 | 3 |
| `Sources/XcodeBuildCommandLine/ResultBundleReader.swift` · `ResultBundleReader`、`BuildResults`、`TestSummary`、`ResultIssue`、`TestFailure` | 新增 | 经 swift-subprocess 跑 `xcrun xcresulttool get build-results` / `get test-results summary` 并解码；有失败的测试时再读 `get test-results tests` 的测试树（`TestTree`、`TestNode`）给失败补上文件与行号 | 结构化诊断来源 | 4 |
| `Sources/XcodeBuildCommandLine/SourceLocation.swift` · `SourceLocation` | 新增 | 从 `sourceURL` 解析文件与行列；在当前目录之内时显示相对路径 | 报告里可点击、可定位 | 4 |
| `Sources/XcodeBuildCommandLine/ActionReport.swift` · `ActionReport`、`ReportedIssue`、`TestCounts`、`ActionReportRenderer` | 新增 | 汇总 `ActionOutcome` 与结果包内容；去掉重复与无用的条目（`withoutNoise`）；渲染 text 与 json；没有别的能解释失败时附日志摘录（`LogExcerpt`：日志里的 `error:` 行，没有就是最后几行） | 报告 | 4 |
| `Sources/XcodeBuildCommandLine/ProjectQueries.swift` · `SchemeListing`、`AppPathResolver`、`ApplicationProduct`、`AppPathError` | 新增 | `-list` 的隔离与输出；`-showBuildSettings` 取 app 产物路径 | schemes / app-path | 5 |
| `Sources/XcodeBuildCommandLine/FailureMessage.swift` | 新增 | 查询失败时只印 xcodebuild 自己的 `error:` 行，没有就印错误描述 | schemes / app-path 出错时一眼看到原因 | 5（实测后） |
| `Tests/XcodeBuildTests/Support/*.swift` → `Tests/TestingSupport/` | 移动 | `FakeXcodeBuild`（多一个 `named:` 参数，用来假扮 xcrun）、`Fixtures`、`RealXcodeBuild` 与录制用的命令类型，改为 `package` 访问级别；`XcodeBuildTests` 各文件加 `import TestingSupport` | 新旧测试共用替身与夹具 | 1 |
| `Tests/XcodeBuildCommandLineTests/*.swift` | 新增 | 参数渲染、选设备、结果包位置与清理、退出状态、结果包解码与报告渲染、schemes、app-path | 逐步的行为清单 | 2–5 |
| `Tests/Fixtures/Outputs/Xcode-{27.2,26.6}/build-results-*.json`、`test-results-summary-failures.json` | 新增 | 两个版本录的 `build-results`（编译错误、test 动作；27.2 另有占位错误与编译失败的 test 动作）、`test-results summary` 与 `test-results tests`；`-showdestinations`、`-list` 沿用已有夹具 | 解码测试不依赖真实构建 | 4 |
| `Tests/SwiftXcodeBuildCommandTests/*.swift` | 新增 | 子命令解析与校验报错 | 命令行就是契约 | 1、2 |
| `Tests/XcodeBuildCommandLineTests/RealBuildTests.swift` | 新增 | `SWIFT_XCODE_BUILD_TESTS_BUILD=1` 时对一个最小工程真跑 build / test，核对报告与退出状态 | 端到端验证 | 6 |
| `Install swift-xcode-build.command` | 新增 | 仿 build-slot：经 `queued-build` 做 release 构建，链接到 `~/.local/bin/swift-xcode-build`，支持 `--non-interactive` | 三台机器安装 | 6 |
| `README.md` | 修改 | 加「命令行工具」一节 | 对外说明 | 6 |
| `Documentations/Guides/CommandLineTool.md` | 新增 | 使用指南：子命令、平台与选设备、结果包位置、报告格式与 JSON schema、退出状态 | 调用方契约 | 6 |
| `Documentations/README.md`、`Documentations/Evolutions/README.md` | 修改 | 登记本提案与使用指南 | 索引 | 0、6 |
| `Documentations/Glossary.md` | 修改 | 登记「结果包」「运行产物目录」等新术语 | 术语表 | 6 |
| `Sources/XcodeBuildCommandLine/BuildTiming.swift` · `BuildLog`、`BuildLogSection`、`BuildTiming` | 新增 | 解码 `get log --type build`；按 target 汇总任务耗时，列最慢的 target 与任务（不到 0.05 秒的不列） | `--timing` | 8 |
| `Sources/XcodeBuildCommandLine/RunComparison.swift` · `SavedReports`、`RunComparison`、`RunComparisonRenderer` | 新增 | 读回存下的报告、找同动作同 scheme 的上一次；比较两次运行并渲染 | `report`、`compare` | 8 |
| `Sources/XcodeBuildCommandLine/RunArtifactsLocation.swift` · `RunArtifacts`、`RunReferenceError` | 修改 | 每次运行多一个 `.json`；列出运行、解析 `latest` / `latest~N` / 运行名 / 文件路径 | 回看与对比 | 8 |
| `Sources/XcodeBuildCommandLine/ActionReport.swift` · `ActionReportJSON` | 修改 | 可解码、能还原成 `ActionReport`；加 `signal`、`timing` 字段；文本报告加耗时一节 | 存下的报告能读回 | 8 |
| `Sources/XcodeBuildCommandLine/ActionRunner.swift` | 修改 | `readsTiming`；运行结束时存报告 | 同上 | 8 |
| `Sources/SwiftXcodeBuildCommand/RunSubcommands.swift` · `ReportSubcommand`、`CompareSubcommand` | 新增 | 两个子命令；`build` / `test` 加 `--timing` | 入口 | 8 |
| `Tests/XcodeBuildCommandLineTests/TimingAndRunTests.swift`、`Tests/Fixtures/Outputs/Xcode-*/log-build.json` | 新增 | 耗时、存下的报告、运行引用、对比的行为测试与两个版本的构建日志夹具 | 行为清单 | 8 |
| iCloud `Repositories/Scripts/queued-build.sh` | 修改 | 限核（`--jobs`、`--parallel-testing-workers`）、`startsBuild`、拒绝大工程认 `swift-xcode-build`；删 `xcodebuildmcp` 分支 | 构建队列 | 7 |
| iCloud `Repositories/Scripts/queued-build.md` | 修改 | 同步用法 | 文档 | 7 |
| iCloud `AgentInstructions/Global/Shared.md` | 修改 | 第一级回退、`queued-build` 示例、`sim-use` 一句 | 全局指令（改完 render 与 check） | 7 |
| iCloud `AgentInstructions/Global/Codex.md` | 修改 | 删「保留在本地：`xcodebuildmcp-cli`」 | skill 已删除 | 7 |
| iCloud `AgentInstructions/Global/Skills/xcode-build-and-test/SKILL.md` | 修改 | 第一级换成新工具；隔离表与限核表 | agent 用法 | 7 |
| iCloud `AgentInstructions/Global/Skills/xcode-build-and-test/references/swift-xcode-build-cli.md` | 新增 | 新工具的常用命令与报告读法 | 主文件保持精简 | 7 |
| `~/.claude/skills/xcodebuildmcp-cli`、`~/.codex/skills/xcodebuildmcp-cli`（三台机器） | 删除 | 本地 skill | 工具卸载后失效 | 7 |
| iCloud `Repositories/Claude/Global/hooks/mirror-config.sh` | 修改 | 删 `EXCLUDED` 里的 `skills/xcodebuildmcp-cli` | 例外不再需要 | 7 |
| iCloud `AgentInstructions/Global/Skills/maintain-agent-config/SKILL.md` | 修改 | 删两处 `xcodebuildmcp-cli` 例外 | 同上 | 7 |
| iCloud `AgentInstructions/Global/Skills/tart-macos-xcode-vm/SKILL.md` | 修改 | XcodeBuildMCP 的提法换成通用的宿主机构建命令 | 工具卸载 | 7 |
| 三台机器的 Homebrew | 删除 | `brew uninstall xcodebuildmcp && brew untap getsentry/xcodebuildmcp` | 替换完成 | 7 |

## 架构图

改了什么：

```text
swift-xcode-build (package)
├── XcodeBuild                          library product, public API unchanged
├── + XcodeBuildCommandLine             target, not a product
│     ├── + ActionRequest ──────────────▶ XcodeBuild.BuildCommand
│     ├── + DestinationResolver ────────▶ XcodeBuild.ShowDestinationsCommand
│     ├── + ActionRunner ───────────────▶ XcodeBuild.XcodeBuildTool.run(_:body:)
│     │       └── + ExecutableLocator    xcodebuild from PATH
│     ├── + RunArtifactsLocation         <DerivedData>/Logs/swift-xcode-build/*.{xcresult,log,json}
│     ├── + ResultBundleReader ─────────▶ xcrun xcresulttool (swift-subprocess)
│     ├── + ActionReport                 text | json, saved as <run>.json
│     ├── + BuildTiming                  from xcresulttool get log --type build
│     ├── + RunComparison, SavedReports  report and compare read the saved <run>.json
│     └── + SchemeListing, AppPathResolver ─▶ ListCommand, ShowBuildSettingsCommand
├── + SwiftXcodeBuildCommand            executable product "swift-xcode-build" (ArgumentParser)
│     └── build | test | schemes | app-path | report | compare
└── + TestingSupport                    FakeXcodeBuild, moved from XcodeBuildTests

agent toolchain on each machine
- /opt/homebrew/bin/xcodebuildmcp       Homebrew, Node, 217 MB
+ ~/.local/bin/swift-xcode-build ──▶ <repository>/.build/release/swift-xcode-build
~ queued-build.sh                       cap and hook: xcodebuildmcp → swift-xcode-build
~ Shared.md, xcode-build-and-test       tier 1: XcodeBuildMCP CLI → swift-xcode-build
- skill xcodebuildmcp-cli
```

一次 test 的流程：

```text
queued-build swift-xcode-build test --platform ios-simulator --scheme App --derived-data-path D
└─ queued-build: waits for the lock, appends --jobs 8 --parallel-testing-workers 8
   └─ swift-xcode-build test
      ├─ DestinationResolver
      │    xcodebuild -showdestinations -scheme App -derivedDataPath D
      │    → id=<UDID>   (newest iOS, iPhone before iPad)
      ├─ RunArtifactsLocation
      │    D/Logs/swift-xcode-build/test-<timestamp>.xcresult and .log; keep the newest 10
      ├─ ActionRunner
      │    xcodebuild test -scheme App -destination id=<UDID> -derivedDataPath D
      │      -resultBundlePath <bundle> -jobs 8 -maximum-parallel-testing-workers 8 [-- arguments]
      │    each log line → <log file> (and stderr with --verbose)
      ├─ ResultBundleReader
      │    xcrun xcresulttool get build-results        --path <bundle> --compact
      │    xcrun xcresulttool get test-results summary --path <bundle> --compact
      │    xcrun xcresulttool get test-results tests   --path <bundle> --compact   (when tests failed)
      │    xcrun xcresulttool get log --type build     --path <bundle> --compact   (with --timing)
      ├─ ActionReport → stdout (text or json); log excerpt when nothing else explains a failure
      │    and D/Logs/swift-xcode-build/test-<timestamp>.json for report and compare
      └─ exit with xcodebuild's status
```

## 详细设计

### 选项与渲染

```swift
public struct Platform: RawRepresentable, Sendable, Hashable, CaseIterable {
    public var rawValue: String                       // "macos", "ios-simulator", …
    public var destinationPlatform: DestinationPlatform
    public var isSimulator: Bool
    public var isDevice: Bool                          // ios, tvos, watchos, visionos
}

public enum ActionKind: Sendable, Hashable {
    case build(forTesting: Bool)
    case test(withoutBuilding: Bool)
}

public struct DestinationRequest: Sendable, Hashable {
    public var platform: Platform
    public var simulator: String?                      // name or UDID
    public var device: String?                         // name or UDID
    public var operatingSystemVersion: String?
    public var architecture: String?
}

public struct ActionRequest: Sendable, Hashable {
    public var kind: ActionKind
    public var container: ProjectContainer             // .automatic when neither --workspace nor --project
    public var scheme: String
    public var configuration: String?
    public var destination: DestinationRequest
    public var derivedDataPath: FilePath?
    public var jobCount: Int?
    public var parallelTestingWorkerCount: Int?
    public var onlyTesting: [String]
    public var skipTesting: [String]
    public var testPlan: String?
    public var additionalArguments: [String]           // everything after --

    public func makeBuildCommand(destination: DestinationSpecifier, resultBundlePath: FilePath) -> BuildCommand
}
```

`--platform` 到 destination 的对应：

| `--platform` | build | test |
|---|---|---|
| `macos` | `platform=macOS`（有 `--arch` 时加 `arch=`） | 同左 |
| `mac-catalyst` | `platform=macOS,variant=Mac Catalyst` | 同左 |
| `ios` / `tvos` / `watchos` / `visionos` | 有 `--device` 用它，否则 `generic/platform=<平台>` | 必须给 `--device`，否则参数错误（64） |
| `*-simulator` | `--simulator` 或自动挑 | 同左 |

`--simulator` / `--device` 的值匹配 `^[0-9A-Fa-f-]{25,}$` 时按 `id=` 渲染，否则按 `name=`，有 `--os` 时加 `OS=`。

### 自动挑模拟器

```swift
public struct DestinationResolver: Sendable {
    public var tool: XcodeBuildTool
    public func resolve(_ request: DestinationRequest, container: ProjectContainer, scheme: String,
                        derivedDataPath: FilePath?) async throws -> ResolvedDestination
}

public struct ResolvedDestination: Sendable, Hashable {
    public var specifier: DestinationSpecifier
    public var displayName: String                     // "iPhone 17 Pro (iOS 27.2)"
    public var wasChosenAutomatically: Bool
}
```

筛选：`ShowDestinationsCommand` 结果里 `platform` 等于「`<平台> Simulator`」、有具体 `id`、不是占位项的条目。排序：系统版本降序（按数字分段比较），同版本时名字以 `iPhone` 开头的在前，其余保持 xcodebuild 的顺序。一台都没有时报错并列出该 scheme 可用的 destination。

### 运行产物与清理

```swift
public struct RunArtifactsLocation: Sendable {
    public static let keptRunCount = 10
    public init(derivedDataPath: FilePath?, temporaryDirectory: FilePath)
    public func allocate(action: String, at date: Date) throws -> RunArtifacts   // creates the directory, prunes old runs
}

public struct RunArtifacts: Sendable, Hashable {
    public var resultBundlePath: FilePath              // …/test-20261130T021500Z.xcresult
    public var logPath: FilePath                       // …/test-20261130T021500Z.log
}
```

时间戳用 UTC 的 `yyyyMMdd'T'HHmmss'Z'`，同一秒冲突时追加 `-2`、`-3`。清理按文件名排序，删到只剩最近 `keptRunCount` 组，只删本目录下符合命名的条目。

### 执行与退出状态

```swift
public struct ActionRunner: Sendable {
    public var tool: XcodeBuildTool                    // executablePath from ExecutableLocator
    public var logEchoDestination: FileDescriptor?     // .standardError for --verbose
    public func perform(_ request: ActionRequest) async throws -> ActionReport   // destination → artifacts → xcodebuild → result bundle
    public func run(_ command: BuildCommand, logPath: FilePath) async throws -> ActionOutcome
}

public struct ActionOutcome: Sendable, Hashable {
    public var terminationStatus: XcodeBuildTerminationStatus
    public var duration: Duration
    public var logTail: [String]
}
```

`XcodeBuildTool.run(_:body:)` 在退出状态非 0 时抛 `commandFailed`。`ActionRunner` 接住它，取出 `terminationStatus` 与 `outputTail` 组成 `ActionOutcome`，不当成工具自身的失败。只有 `executionFailed`（启动不了 xcodebuild）、`cancelled` 等才往上抛。根命令把 `.exited(status)` 映射成同样的退出状态，`.signaled(signal)` 映射成 `128 + signal`。

### 读结果包

```swift
struct ResultBundleReader: Sendable {
    func buildResults(at bundle: FilePath) async throws -> BuildResults
    func testSummary(at bundle: FilePath) async throws -> TestSummary
    func testTree(at bundle: FilePath) async throws -> TestTree   // get test-results tests, only when tests failed
    func buildLog(at bundle: FilePath) async throws -> BuildLog   // get log --type build, only with --timing
}

struct ResultIssue: Decodable, Sendable, Hashable {
    var issueType: String?
    var message: String
    var targetName: String?
    var sourceURL: String?
}

struct BuildResults: Decodable, Sendable, Hashable {
    var status: String?
    var errorCount: Int
    var warningCount: Int
    var errors: [ResultIssue]
    var warnings: [ResultIssue]
    var analyzerWarnings: [ResultIssue]
}

struct TestFailure: Decodable, Sendable, Hashable {
    var testName: String
    var targetName: String?
    var testIdentifierString: String?
    var failureText: String
    var location: SourceLocation?   // filled in from the test tree, not decoded
}

struct TestSummary: Decodable, Sendable, Hashable {
    var result: String
    var totalTestCount: Int
    var passedTests: Int
    var failedTests: Int
    var skippedTests: Int
    var expectedFailures: Int
    var testFailures: [TestFailure]
}
```

经 swift-subprocess 跑 `/usr/bin/xcrun xcresulttool …`，继承 `DEVELOPER_DIR`。字段名以第 4 步录下的 27.2 与 26.6 fixture 为准；缺的字段按空值解码，两个版本共用一套模型。结果包不存在、或 `xcresulttool` 失败时，报告附日志摘录并加一行 `note:`，退出状态不变。

- **行列号**：`sourceURL` 片段里的行列号从 0 开始，`SourceLocation` 换算成编译器打印的从 1 开始的形式。
- **失败测试的位置**：`test-results summary` 的失败条目没有源码位置，要读 `test-results tests` 的测试树。Xcode 27 的失败节点带 `sourceLocation`（`filePath`、`lineNumber`，从 1 开始）；Xcode 26 只把 `File.swift:6: ` 写在失败消息前面，工具从消息里解析。树与摘要按 target、测试标识和出现顺序对应（`TestTree.locating(_:)`）。
- **构建前就失败**：结果包里只有 `xcodebuild encountered an error (N)` 这条占位错误，按「没有别的能解释失败」处理，附日志摘录。
- **耗时**：`get log --type build` 的根节点 `duration` 是构建耗时，`subsections` 是各任务（标题、`startTime`、`duration`、命令详情里的 target 名）。只统计顶层任务，批量编译下的逐文件子节点不重复计。

### 报告

文本格式（失败时）：

```text
** TEST FAILED ** exit 65 · 1m12s · App · Debug · iPhone 17 Pro (iOS 27.2, chosen automatically)
error: Sources/App/LoginView.swift:42:17: cannot find 'session' in scope [App]
warnings: 12 (pass --warnings to list them)
tests: 120 passed, 2 failed, 3 skipped
failed: AppTests/LoginTests/testInvalidPassword(): Tests/LoginTests.swift:44: XCTAssertEqual failed: ("401") is not equal to ("403")
result: /Volumes/DerivedData/…/Logs/swift-xcode-build/test-20261130T021500Z.xcresult
log: /Volumes/DerivedData/…/Logs/swift-xcode-build/test-20261130T021500Z.log
```

- 成功时只有状态行、警告数、测试计数和两行路径。
- JSON 是一个对象：`schemaVersion`（1）、`action`、`succeeded`、`exitStatus`、`durationSeconds`、`scheme`、`configuration`、`destination`、`errors[]`、`warnings[]`（仅 `--warnings` 时有内容，计数总是给）、`tests`（只在 test 时有）、`resultBundlePath`、`logPath`、`logExcerpt`（没有别的能解释失败时才有）、`notices`。字段写进使用指南，改字段要升 `schemaVersion`。
- 路径在当前目录之内时显示相对路径，否则显示绝对路径。

### schemes 与 app-path

- `schemes`：`ListCommand(container)`；给了 `--derived-data-path` 时加 `UserDefaultOverride("IDECustomDerivedDataLocation", path)`。文本输出每行一个 scheme；工程另有 `targets:`、`configurations:` 两段。
- `app-path`：`ShowBuildSettingsCommand`，destination 解析同 build，取 `PRODUCT_TYPE` 以 `com.apple.product-type.application` 开头的 target，输出 `TARGET_BUILD_DIR` 拼 `FULL_PRODUCT_NAME`。只有一个时只打印路径；多个时每行 `<target>: <path>`；一个都没有时报错（退出 1）。

## 替代方案考量

- **升级到 MobileBuildMCP**：要改的配套和本方案一样多，换来的是继续依赖一个大部分功能用不到的 Node 应用，下次上游改名或改 schema 还得再跟一次（2.7.0 刚把结构化结果升到 schema 版本 3）。否。
- **只用 `xcodebuild | xcsift`（现在的第二级）**：不会自动选设备、不存结果包；xcsift 的测试摘要有过误报，退出码要靠 `${PIPESTATUS[0]}` 才能拿到。可以兜底，不适合当第一级。否。
- **自己解析构建日志文本**：xcodebuild 的日志格式没有契约，Swift 编译器、clang、链接器、swift-testing 的格式各不相同，xcsift 的误报就是这么来的。结果包是 Apple 给 Xcode 自己用的结构化格式，`xcresulttool` 有带版本的 schema。否。
- **另建独立仓库放工具**：agent 起初推荐这样，好让公开的库不掺机器上的约定。用户选择放进本包。本方案因此把约定都留在调用方：产物目录由参数给，排队和限核归 `queued-build`。
- **写成 shell 脚本**：结果包的 JSON 解码、选设备的排序、清理逻辑在 zsh 里难写也难测，还用不上本库的类型。否。
- **把结果包模型做成 `XcodeBuild` 的公开 API**：`xcresulttool` 不是 xcodebuild，放进库要先定一套长期稳定的公开类型。第一版放在内部 target 里，以后有别的使用方再提升。暂缓。
- **工具内置默认产物目录（按 agent 名或环境变量推出）**：会把这几台机器的路径约定写进公开工具；agent 经 ssh 在远端构建时也拿不到本机会话的环境变量，会悄悄落回默认 DerivedData。否，继续显式传 `--derived-data-path`。
- **`generic/platform=iOS Simulator` 作为模拟器 build 的默认 destination**：不用查设备，但会把 `ARCHS` 里的架构都编一遍（第 2 步验证）。否，自动挑一台具体模拟器。

## 影响

### 源码兼容性（source compatibility）

**纯新增。** `XcodeBuild` 模块的公开 API 不变，现有调用点不受影响。唯一会被注意到的变化：包多了 swift-argument-parser 依赖，依赖本包的项目解析时会把它拉进 `Package.resolved`，但不会编译它（只依赖 `XcodeBuild` product 的不构建可执行 target）。

命令行本身也是一份契约：改子命令、选项名、退出状态或 JSON 字段都算破坏性变化，按下文「API 演进与废弃策略」处理。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`XcodeBuildTests` 的假 xcodebuild 移进 `TestingSupport`，测试 target 改依赖它，测试内容不变。
- 下游仓库：目前没有仓库依赖本包（还没打 tag）。
- 机器上的 agent 工具链：`queued-build`、全局指令、`xcode-build-and-test` skill 从 XcodeBuildMCP 切到新工具（第 7 步）。在第 7 步完成之前，两套并存，agent 照旧用 XcodeBuildMCP。
- RuntimeViewer 的 `.xcodebuildmcp/config.yaml` 卸载后失去作用，删不删由 RuntimeViewer 自己决定。

### 文档与示例

- `README.md` 加「命令行工具」一节：安装、四个子命令的最小示例。
- 新增使用指南 `Documentations/Guides/CommandLineTool.md`，登记进 `Documentations/README.md` 与本提案的「配套文档」。
- 实现说明 `Internal/XcodeBuildWrapperImplementation.md` 是否追加一节，在落地时判断（取决于结果包读取是否有从代码看不出的坑）。

## API 演进与废弃策略

- 没有被替代的旧 API。
- 命令行接口在 0.x 期间允许调整，但每次改动都要同批更新使用指南和 `xcode-build-and-test` skill 的用法；JSON 输出以 `schemaVersion` 区分，改字段即升版本。
- 不涉及 semver major 跃迁；是否以及何时打 0.1.0 由用户另定。

## 落地步骤

0. **提案入库**（已完成）—— 改动地图里的两个 README 行（登记 `draft`）
   - 行为：无代码变化。

1. **骨架**（已完成）—— `Package.swift`、`SwiftXcodeBuild`、`CommonOptions`（结构）、`TestingSupport` 的移动、`SwiftXcodeBuildCommandTests`
   - 行为：`rootCommandListsFourSubcommands`
   - 行为：`versionOptionPrintsPackageVersion`
   - 行为：`workspaceAndProjectTogetherIsAUsageError`
   - 行为：`existingXcodeBuildTestsStillPassWithSharedFake`

2. **请求与选设备**（已完成）—— `Platform`、`DestinationRequest`、`DestinationResolver`、`ActionRequest`、`CommonOptions`（校验）、`ActionSubcommands`（解析部分）、showdestinations fixture
   - 行为：`macOSPlatformRendersPlatformMacOSDestination`
   - 行为：`architectureOptionAddsArchKey`
   - 行为：`macCatalystPlatformRendersMacCatalystVariant`
   - 行为：`deviceBuildWithoutDeviceUsesGenericDestination`
   - 行为：`deviceTestWithoutDeviceIsAUsageError`
   - 行为：`simulatorValueThatLooksLikeUDIDRendersIdentifier`
   - 行为：`simulatorNameWithOSVersionRendersNameAndOS`
   - 行为：`simulatorWithoutNamePicksNewestOperatingSystem`
   - 行为：`automaticSimulatorChoicePrefersIPhoneOnTies`
   - 行为：`noMatchingSimulatorListsAvailableDestinations`
   - 行为：`jobsOptionsRenderJobsAndParallelTestingWorkers`
   - 行为：`argumentsAfterTerminatorAreAppendedLast`
   - 行为：`testFilteringOptionsRenderOnlyAndSkipTesting`
   - 行为：`genericSimulatorDestinationBuildsEveryArchitecture`（实测验证上文推测，记入调研；不是回归测试）

3. **执行、产物与退出状态**（已完成）—— `ExecutableLocator`、`RunArtifactsLocation`、`ActionRunner`、`ActionSubcommands`（执行部分）
   - 行为：`xcodebuildIsFoundOnPathBeforeUsrBin`
   - 行为：`missingXcodebuildOnPathFallsBackToUsrBin`
   - 行为：`artifactsLiveUnderDerivedDataLogs`
   - 行为：`artifactsFallBackToTemporaryDirectoryWithoutDerivedData`
   - 行为：`sameSecondRunsGetDistinctNames`
   - 行为：`pruningKeepsTheNewestTenRuns`
   - 行为：`pruningLeavesUnrelatedFilesAlone`
   - 行为：`fullLogIsWrittenToLogFile`
   - 行为：`verboseEchoesLogToStandardError`
   - 行为：`exitStatusOfXcodebuildIsPropagated`
   - 行为：`signalTerminationMapsTo128PlusSignal`
   - 行为：`failingXcodebuildIsNotReportedAsToolFailure`

4. **读结果包与报告**（已完成）—— `ResultBundleReader` 与模型、`SourceLocation`、`ActionReport`、`ActionReportRenderer`、27.2 与 26.6 的结果包 fixture
   - 行为：`buildResultsDecodeFromXcode27Fixture`
   - 行为：`buildResultsDecodeFromXcode26Fixture`
   - 行为：`testSummaryDecodesFailuresAndCounts`
   - 行为：`sourceURLFragmentYieldsOneBasedLineAndColumn`（按实测定基数）
   - 行为：`pathsInsideWorkingDirectoryAreShownRelative`
   - 行为：`buildFailureReportListsErrorsWithLocationAndTarget`
   - 行为：`warningsAreCountedButListedOnlyWithFlag`
   - 行为：`testReportListsFailedTestsWithMessages`
   - 行为：`testActionThatFailsToBuildReportsBuildErrors`
   - 行为：`missingResultBundleFallsBackToLogTail`
   - 行为：`unreadableResultBundleKeepsExitStatusAndAddsNotice`
   - 行为：`jsonReportCarriesSchemaVersionAndAllFields`

5. **schemes 与 app-path**（已完成）—— `SchemeListing`、`AppPathResolver`、`QuerySubcommands`、showBuildSettings fixture
   - 行为：`schemesListsWorkspaceSchemes`
   - 行为：`schemesListsProjectTargetsAndConfigurations`
   - 行为：`schemesIsolatesDerivedDataWithUserDefault`
   - 行为：`appPathPrintsTargetBuildDirectoryAndProductName`
   - 行为：`appPathListsEveryApplicationTarget`
   - 行为：`appPathWithoutApplicationTargetFails`

6. **端到端、安装与文档**（已完成）—— `RealBuildTests`、`Install swift-xcode-build.command`、`README.md`、`Guides/CommandLineTool.md`、`Glossary.md`、两个 README
   - 行为：`realMacOSBuildFailureReportsCompilerError`（`SWIFT_XCODE_BUILD_TESTS_BUILD=1`）
   - 行为：`realMacOSTestFailureReportsFailedTestAndExit65`
   - 行为：`realSimulatorBuildSucceedsWithAutomaticSimulator`
   - 行为：`installCommandLinksExecutableIntoLocalBin`（安装脚本已写好，按「自己写的脚本先给用户看」的规则未运行，留到第 7 步与用户确认后再跑）
   - 全部测试在 Xcode 27.2 与 26.6 下各跑一遍（26.6 设 `DEVELOPER_DIR`，scratch 目录另开）。

7. **切换 agent 工具链（仓库外，2026-11-30 完成；MacBook 待补）** —— 改动地图里所有 iCloud 与三台机器的行；改全局指令前先读 `maintain-agent-config` skill。用户选择先收尾、再切换；收尾后用户试用并同意替换，同时要求去掉 xcsift，范围与偏离见决策日志
   - 行为：`queuedBuildAppendsJobsToSwiftXcodeBuildBuild`
   - 行为：`queuedBuildAppendsParallelTestingWorkersToTest`
   - 行为：`queuedBuildKeepsExplicitJobs`
   - 行为：`hookBlocksUnqueuedSwiftXcodeBuildTest`
   - 行为：`hookAllowsSwiftXcodeBuildSchemesAndAppPath`
   - 行为：`queuedBuildRefusesRemoteOnlyProjectOnCompanyMachine`
   - 行为：`renderedInstructionsPassCheck`
   - 三台机器 `swift-xcode-build --version` 可用之后，才卸载 XcodeBuildMCP。实际：公司那台与 Ultra 装好后卸载；MacBook 当天连不上，安装与卸载留待它上线。

8. **耗时分析、回看与对比**（已完成，2026-11-30 追加）—— 改动地图里标 8 的行
   - 行为：`a recorded build log gives the build time, the slowest targets, and the slowest tasks`（27.2 与 26.6）
   - 行为：`targets rank by their task time, tasks without a target count only toward the build, and nested sections don't count twice`
   - 行为：`tasks and targets that took next to no time aren't listed`
   - 行为：`--timing adds where the build spent its time to the run's report`
   - 行为：`a build log that can't be read leaves the timing out and says so`
   - 行为：`each run saves its full report, which reads back as the same report`
   - 行为：`a run ended by a signal reads back as interrupted`
   - 行为：`a run is named as latest, latest~N, or its name`；`a path to any of a run's files names that run, wherever it is`
   - 行为：`pruning removes a run's saved report with the rest of the run`
   - 行为：`without an older run named, the newer one is compared with the run before it of the same action and scheme`
   - 行为：`a comparison lists fixed and new errors, new and gone warnings, and tests that changed`
   - 行为：`failed tests aren't called passing when the newer run ran no tests`

**收尾时必须判断两件事**（判断结果写进决策日志，不允许沉默跳过）：

- **要不要配套专题文章** —— 使用指南已写（命令行与 JSON 是调用方契约）。第 4 步踩到了结果包读取的坑，所以另写了实现说明（结论见决策日志最后一行）。
- **有没有引入新术语** —— 「结果包」「运行产物目录」已登记进 `Documentations/Glossary.md`。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-11-30 | Created as Draft | XcodeBuildMCP 改名为 MobileBuildMCP，而 agent 只用到它的 build、test 等少数功能，决定用本库写一个自用的命令行工具替代它 |
| 2026-11-30 | 放进本包，不另建仓库 | 用户选择放进 swift-xcode-build。agent 曾建议独立仓库，以免公开库掺进机器上的约定；方案因此把产物目录、队列都留在调用方 |
| 2026-11-30 | 命令名定为 `swift-xcode-build` | 用户选择，与包名一致；agent 曾提议 `apple-build` 以便与 `xcodebuild` 区分 |
| 2026-11-30 | 第一版不做装到模拟器并启动 | 对话记录里 `build-and-run` 只用过 8 次，用户同意推迟 |
| 2026-11-30 | XcodeBuildMCP 保持 2.7.0、不升级 | 新工具落地后一次切换并卸载，配套只改一次；用户同意 |
| 2026-11-30 | Accepted | 用户批准，开始实现；第 7 步（仓库外的工具链切换）动手前再与用户确认一次 |
| 2026-11-30 | In Progress | 第 1–6 步一次写完、作为一个提交落在功能分支上：各步的代码互相依赖，拆开的中间提交编译不过；行为清单的测试按仓库既有风格用句子式的原始标识符命名 |
| 2026-11-30 | 结果包的错误类型改名为 `ResultIssue` | 叫 `Issue` 会与测试里 `import Testing` 的 `Issue` 冲突 |
| 2026-11-30 | 日志回显改为可注入的 `logEchoDestination` | 提案写的是布尔开关 `echoesLog`；改成文件描述符后测试能核对回显内容，命令行仍是 `--verbose` |
| 2026-11-30 | 只有占位错误时也附日志尾部 | 实测 scheme 名写错时结果包只有 `xcodebuild encountered an error (65)`，真正原因只在日志里；日志尾部跳过空行 |
| 2026-11-30 | 不用 `catch where` | Swift 6.2（Xcode 26.6）对类型化 throws 的 `catch where` 编译崩溃，改写后两个版本都能编 |
| 2026-11-30 | 实现完成，待用户看过后收尾 | Xcode 27.2 与 26.6 下全部测试通过（含 `SWIFT_XCODE_BUILD_TESTS_BUILD=1` 的真实构建）；第 7 步（仓库外的工具链切换）等用户确认 |
| 2026-11-30 | 在真实工程上实测 | 用户要求实测：XCOrganizer（macOS app）构建与 `app-path`、FrameworkToolbox 的 iOS 模拟器构建与 914 个测试（与原始日志逐个核对一致）、副本里的编译错误与失败测试、写错 scheme、`--warnings`、JSON 都符合设计；与 XcodeBuildMCP 编同一工程，编译任务数相同、耗时相当 |
| 2026-11-30 | 默认跳过插件与宏的校验 | 实测发现公司那台的 Xcode 默认设置（`IDESkipMacroFingerprintValidation`）关了宏校验，没设的机器上依赖包里未被信任的宏会让无人值守的构建失败；XcodeBuildMCP 也默认带这两个参数。用户批准 |
| 2026-11-30 | 测试因编译失败没跑时不写测试计数 | 这种情况下 xcresulttool 给出全是 0 的计数，「0 passed, 0 failed」会被误读成跑了 0 个测试。用户批准 |
| 2026-11-30 | 报告与提示的四处改进 | 用户让 agent 找用起来别扭的地方后批准：失败测试补上文件和行号（读 `get test-results tests` 的测试树，按测试与顺序对应；Xcode 27 有 `sourceLocation`，26 只在消息前写文件名）；没有诊断时只列日志里含 `error:` 的行、查询失败只印 xcodebuild 的错误行；去掉完全重复的条目、宏展开临时文件里与调用处重复的条目和有别的错误时的「Testing cancelled」；开跑时往 stderr 报目标设备和日志路径。JSON 的 `logTail` 改为 `logExcerpt`（未发布，`schemaVersion` 仍为 1） |
| 2026-11-30 | 追加耗时分析、`report`、`compare` | 用户读了 Tuist 关于让 AI 读懂 Xcode 构建的文章后批准追加。数据取自结果包的构建日志（`xcresulttool get log`），不替换构建服务：后者依赖随时会变的内部协议，还会与构建槽位接管 xcodebuild 的机制叠加。依赖图、关键路径、缓存命中率只有协议里有，不做 |
| 2026-11-30 | 第二批实现完成 | 在 FrameworkToolbox 上实测后又改了三处：不到 0.05 秒的任务与 target 不列（增量构建里全是 `0.0s`）；`1 task` 的单复数；`compare` 不给较早的那次时，找同动作、同 scheme 的上一次，而不是简单的 `latest~1`（否则会拿 build 去比 test）。Xcode 27.2 与 26.6 下全部测试通过 |
| 2026-11-30 | Implemented，编号 0002 | 实现合进 `main`；落地前在 Xcode 27.2 与 26.6 下重跑全部测试，都通过。第 7 步（仓库外的工具链切换）列为后续项：用户选择先收尾、再切换，动手前再确认一次。文档：使用指南已随代码同步；第 4 步踩到的结果包读取的坑（行列号从 0 开始、两个 Xcode 版本给失败测试位置的方式不同、构建前失败只有占位错误），连同去噪、耗时、存下的报告与对比的规则，另写成[实现说明](../Internal/CommandLineToolImplementation.md)；术语表的「运行产物目录」补上存下的报告和指认一次运行的写法，没有别的新术语 |
| 2026-11-30 | 后续：关键路径由 [0003](0003-critical-path-timing.md) 实现 | 第二批时判断「依赖图只有构建服务的协议里有」不对：Swift Build 每次构建都把它写进构建描述目录的 `target-graph.txt` |
| 2026-11-30 | 第 7 步：切换工具链 | 用户试用后同意替换，并要求同时去掉 xcsift。回归实测（macOS、通用 iOS 真机、自动挑模拟器的构建，build-for-testing 加只跑部分测试，各查询与出错情况）没发现工具的问题。`queued-build` 改认 `swift-xcode-build build|test`：受限机器上自动补 `--jobs` 与 `--parallel-testing-workers`（插在 `--` 之前），hook 拦不加前缀的 build 与 test，公司那台照样拒绝大工程。全局指令与 `xcode-build-and-test`（改成两级工具，新增 `references/swift-xcode-build-cli.md`）、`scaffold-apple-app`、`diagnose-bug`、`write-tests`、`maintain-agent-config`、`tart-macos-xcode-vm` 都已改；公司那台与 Ultra 装好并经 ssh 实测，删掉本地 `xcodebuildmcp-cli` skill，卸载 XcodeBuildMCP 与它的 tap。偏离：Claude 的 `mirror-config.sh` 保留 `EXCLUDED` 里那一项，清空它会让开着 `set -u` 的 hook 在 bash 3.2 下展开空数组时报错；swift-xcode-build 不走构建槽位，白名单工程要增量照旧写 `queued-build xcodebuild`。超出原方案、经用户同意的：Personal 与 Org 下 25 个仓库的 agent 指令文件换成新写法并推送（3 个仓库的指令文件有别人未提交的改动，跳过），FormMaster 的构建规则文档在本地提交、推送待用户决定，Fork 下的不改。xcsift 等跳过的那几份改完再卸；MacBook 当天连不上，安装与卸载待补 |
