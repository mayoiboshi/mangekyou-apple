# Mangekyou 代码架构

第四作《美少女万華鏡 -罪と罰の少女-》的 macOS 与 iPad 播放器共用 Swift 脚本运行时。两端分别由 `PlayerSession` 和 `FourthRuntime` 持有 `ScriptMachine`，把平台输入交给脚本机，再依据场景状态、等待条件和媒体请求更新画面及播放。

## 运行时架构

```mermaid
flowchart TB
    subgraph App["应用与平台宿主"]
        MacUI["macOS · MangekyouApplication / PlayerWindow"]
        Mac["PlayerSession"]
        PadUI["iPad · MangekyouPad / FourthTitle"]
        Pad["FourthRuntime"]
        MacUI <-->|输入与画面状态| Mac
        PadUI <-->|输入与画面状态| Pad
    end

    subgraph Core["MangekyouCore"]
        Repo["ScriptModuleCatalog / ScriptRepository<br/>模块选择、路径解析、资源读取"]
        Program["ScriptDocument / ScriptProgram<br/>文档解析、标签与控制块索引"]
        Machine["ScriptMachine<br/>指令调度、调用与作用域、事件和等待"]
        State["ScriptStorage<br/>变量、对象和场景状态"]
        Save["Save 系列<br/>格式校验、状态读写与事务"]
        Repo --> Program --> Machine
        Machine <--> State
        Machine <--> Save
    end

    subgraph Media["MangekyouMedia"]
        Images["ScriptImageRecipe / ResourceImage<br/>图像加载、组合、像素处理"]
    end

    Assets["本机回放配置与资源副本"]
    Slots["独立存档目录"]
    Playback["平台音视频播放"]

    Assets --> Repo
    Assets --> Images
    Mac <-->|推进脚本、读取状态、确认播放事件| Machine
    Pad <-->|推进脚本、读取状态、确认播放事件| Machine
    Mac --> Images
    Pad --> Images
    Mac --> Playback
    Pad --> Playback
    Save <--> Slots
```

箭头表示运行时调用或数据流。构建依赖见 [Swift Package 清单](../native/Package.swift)。`MangekyouApp` 依赖 `MangekyouCore` 和 `MangekyouMedia`，`MangekyouMedia` 依赖 `MangekyouCore`。iPad 通过独立的 [Xcode 工程](../native/iPad/MangekyouPad.xcodeproj/project.pbxproj) 接入两个共享库。

## 源码入口

| 关注点 | 源码定位 |
| --- | --- |
| macOS 游戏库、窗口、平台输入 | [MangekyouApplication](../native/Sources/MangekyouApp/MangekyouApp.swift#L137)、[PlayerSession](../native/Sources/MangekyouApp/PlayerWindow.swift#L457) |
| iPad 入口、资源导入、运行会话 | [MangekyouPad](../native/iPad/MangekyouPad.swift)、[FourthRuntime](../native/iPad/FourthTitle.swift#L106) |
| 模块解析与指令执行 | [ScriptRepository](../native/Sources/MangekyouCore/ScriptRepository.swift#L219)、[ScriptProgram](../native/Sources/MangekyouCore/ScriptMachine.swift#L12)、[ScriptMachine](../native/Sources/MangekyouCore/ScriptMachine.swift#L375) |
| 场景状态、图像和存档事务 | [ScriptStorage](../native/Sources/MangekyouCore/ScriptStorage.swift#L66)、[ScriptImageRecipe](../native/Sources/MangekyouMedia/ScriptImageRecipe.swift#L6)、[SaveTransaction](../native/Sources/MangekyouCore/SaveTransaction.swift#L6) |

## 本机研究与回放

[tools/](../tools/) 中的 Python 脚本负责本机资源准备、静态研究与验证。工作区还包含 `MangekyouScript` 无界面回放入口和 `MangekyouInspect` 检查入口，当前 Swift Package 清单未注册这两个入口。 [回放入口](../native/Sources/MangekyouScript/main.swift#L701) · [检查入口](../native/Sources/MangekyouInspect/main.swift#L80)

架构关系的证据范围为基准提交 `ba8e3914945cc31873f66582b7193c426260a145` 的静态源码、构建配置与上述本机研究入口。整作兼容性和原版执行等价性在本次架构梳理中为 `not_tested`。

## 全系列目标架构

本页记录第四作的产品宿主实现。第五作目前由私有 macOS CLI 研究宿主调用共享 MangekyouCore 验证，尚未接入产品 UI 或标记为完整支持。系列导入、发行版与汉化识别以及引擎适配器的设计见 [全系列播放器目标技术架构](44-series-technical-architecture.md)。
