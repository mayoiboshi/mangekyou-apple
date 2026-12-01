# 图像与媒体播放

## Purpose

定义共享图像处理和平台媒体播放之间的职责。证据为基准提交 `ba8e391` 的 [图像配方](../../../native/Sources/MangekyouMedia/ScriptImageRecipe.swift)、[macOS 播放器](../../../native/Sources/MangekyouApp/PlayerWindow.swift) 与 [iPad 宿主](../../../native/iPad/FourthTitle.swift) 静态源码。实际音视频同步与像素等价为 `not_tested`。

## Requirements

### Requirement: 场景图像使用本机资源和图像配方

平台宿主 SHALL 使用共享媒体层解析场景所需且已有图像配方的资源。

#### Scenario: 场景引用已配置图像

- **WHEN** 脚本产生场景图层且对应图像配方与资源可用
- **THEN** 平台宿主可使用共享媒体层得到图层所需图像

### Requirement: 平台宿主处理媒体请求

平台宿主 SHALL 处理支持的脚本音视频请求，并向脚本机提供相关等待所需的播放状态或回执。

#### Scenario: 音频通道播放完成

- **WHEN** 宿主收到脚本控制的音频通道播放完成事件
- **THEN** 宿主将完成事件关联到对应通道和播放实例
