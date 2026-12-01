# 游戏与资源导入

## Purpose

在 macOS 和 iPad 上为第四作建立本机运行输入。证据为基准提交 `ba8e391` 的 [macOS 导入入口](../../../native/Sources/MangekyouApp/MangekyouApp.swift)、[iPad 宿主](../../../native/iPad/FourthTitle.swift) 与 [README](../../../README.md) 的静态行为描述。真实资源导入为 `not_tested`。

## Requirements

### Requirement: macOS 使用与原版匹配的本机回放配置

macOS 播放器 SHALL 使用与第四作原版文件匹配的本机回放配置和独立资源副本启动。

#### Scenario: 启动已配置的第四作

- **WHEN** 用户导入包含 `GameData/` 的原版目录，且本机有匹配的回放配置和所需资源副本
- **THEN** 用户可以从游戏库打开独立播放器窗口
- **AND** 原版目录保持只读

### Requirement: iPad 使用本机导出的资源目录

iPad 播放器 SHALL 支持通过目录选择器导入面向 iPad 导出的第四作资源目录。

#### Scenario: 用户选择第四作导出目录

- **WHEN** 用户在 iPad 上选择包含所需本机回放配置和资源的导出目录
- **THEN** iPad 播放器以该目录作为第四作资源输入
