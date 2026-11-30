# Documentations

swift-xcode-build 的项目文档索引。

| 文档 | 说明 |
|------|------|
| [Evolutions/README.md](Evolutions/README.md) | 演进提案及其状态 |
| [Evolutions/0001-xcodebuild-wrapper-initial-design.md](Evolutions/0001-xcodebuild-wrapper-initial-design.md) | 初始设计：命令值类型 + 执行器、result builder DSL、覆盖范围、执行与取消语义、错误模型 |
| [Evolutions/0002-command-line-tool.md](Evolutions/0002-command-line-tool.md) | 命令行工具 `swift-xcode-build`：替代 XcodeBuildMCP 的 build、test、schemes、app-path，另有耗时分析、回看与对比 |
| [Evolutions/draft-critical-path-timing.md](Evolutions/draft-critical-path-timing.md) | 提案（In Progress）：`--timing` 加上关键路径，依赖图读 Swift Build 写在 DerivedData 里的 `target-graph.txt` |
| [Guides/RunningXcodeBuild.md](Guides/RunningXcodeBuild.md) | 使用指南：快速上手，以及日志的生命周期、取消的信号序列、退出状态即答案、输出上限、`-derivedDataPath` 与 scheme、导出选项占位符等从签名看不出的契约 |
| [Guides/CommandLineTool.md](Guides/CommandLineTool.md) | 命令行工具 `swift-xcode-build` 使用指南：六个子命令、平台与自动挑模拟器、结果包与日志的位置、报告与 JSON 字段、`--timing`、回看与对比、退出状态 |
| [Internal/CommandLineToolImplementation.md](Internal/CommandLineToolImplementation.md) | 命令行工具的实现说明：结果包在 Xcode 26 与 27 上的差异（行列号、失败测试的位置、占位错误）、去噪规则、耗时的算法、存下的报告与对比的规则 |
| [Internal/XcodeBuildWrapperImplementation.md](Internal/XcodeBuildWrapperImplementation.md) | 实现说明：两类命令的执行方式、闭包返回后读完日志、DSL 机制的取舍与报错实测、xcodebuild 各版本的输出差异，以及与提案的差异 |
| [Glossary.md](Glossary.md) | 术语表：查询命令与动作命令、能力协议、组件、destination specifier、user default 覆盖、宽限期、结果包、运行产物目录 |
