# 原生脚本运行

## Purpose

定义 Swift 脚本机与宿主之间的执行边界。证据为基准提交 `ba8e391` 的 [ScriptMachine](../../../native/Sources/MangekyouCore/ScriptMachine.swift) 和 [ForTests](../../../native/Tests/MangekyouCoreTests/ForTests.swift) 源码。整作兼容性为 `not_tested`。

## Requirements

### Requirement: 脚本机在等待边界暂停

脚本机 SHALL 在支持的输入、计时或媒体等待处保留执行状态，由宿主提供对应的输入、时钟推进或播放回执。

#### Scenario: 脚本等待用户输入

- **WHEN** 脚本执行到需要用户确认的等待指令
- **THEN** 脚本机暂停执行后续指令
- **AND** 宿主提交满足等待条件的输入后，脚本机继续执行

### Requirement: 未支持的指令终止当前执行

脚本机 SHALL 在无法执行的指令或记录处停止，并记录具体的失败原因。

#### Scenario: 运行遇到不支持的指令

- **WHEN** 脚本机遇到不支持的指令
- **THEN** 当前运行以 `unsupported` 停止
- **AND** 追踪信息包含停止原因
