# 存档与读档

## Purpose

定义有证据支持的存档写入、恢复和失败边界。证据为基准提交 `ba8e391` 的 [存档事务](../../../native/Sources/MangekyouCore/SaveTransaction.swift) 和 [SaveEnvelopeTests](../../../native/Tests/MangekyouCoreTests/SaveEnvelopeTests.swift) 源码。整作存读档覆盖为 `not_tested`。

## Requirements

### Requirement: 支持的执行状态可保存并恢复

播放器 SHALL 将受支持的脚本执行状态写入独立存档目录，并在读档后从对应的执行位置恢复。

#### Scenario: 读回支持的等待状态

- **WHEN** 用户加载已通过格式和执行状态校验的等待状态存档
- **THEN** 播放器恢复对应的脚本位置和等待上下文

### Requirement: 不支持的存档状态明确失败

播放器 SHALL 遇到无法安全序列化的执行状态时拒绝保存，并提供失败原因。

#### Scenario: 存档包含未支持的作用域状态

- **WHEN** 当前等待状态包含存档编码器未支持的作用域状态
- **THEN** 保存请求失败并报告原因

### Requirement: 中断的存档事务可恢复

存档写入 SHALL 使用事务协调需要同时更新的存档文件。

#### Scenario: 覆盖存档在事务提交前中断

- **WHEN** 存档文件对的替换在提交前中断
- **THEN** 事务恢复后保留原有存档文件对
- **AND** 后续存档请求仍可执行
