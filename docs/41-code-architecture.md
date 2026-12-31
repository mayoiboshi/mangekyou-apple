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

箭头表示运行时调用或数据流。构建依赖见 [Swift Package 清单](../native/Package.swift)。`macOS` 可执行目标生成 `Mangekyou`，依赖 `MangekyouCore` 和 `MangekyouMedia`，`MangekyouMedia` 依赖 `MangekyouCore`。iPad 通过独立的 [Xcode 工程](../native/iPad/MangekyouPad.xcodeproj/project.pbxproj) 接入两个共享库。

### 平台与作品目录

[macOS](../native/macOS/) 和 [iPad](../native/iPad/) 分别放置两个平台的入口。脚本与媒体的共享实现仍在 `Sources/MangekyouCore` 和 `Sources/MangekyouMedia`。作品目录按实际归属拆分，跨作品使用的窗口、输入、音频和设置保留在平台目录。

[第一作](../native/Sources/Titles/Title01/README.md)、[第二作](../native/Sources/Titles/Title02/README.md) 和 [第五作](../native/Sources/Titles/Title05/README.md) 的 `Core/`、`Media/` 和 `macOS/` 分别由上述两个共享库和 macOS 可执行目标编译。清单显式登记作品目录。第五作专用桌面构建额外使用 `Desktop/`。[第三作](../native/Sources/Titles/Title03/README.md) 使用 V5 脚本与状态格式，通过 `MANGEKYOU_RUNTIME=v5` 和 [SharedSources.txt](../native/Sources/Titles/Title03/SharedSources.txt) 在同一 SwiftPM 目标中隔离构建，避免与默认 V11 同名脚本机混编。预留的空目录不参与构建。

## 源码入口

| 关注点 | 源码定位 |
| --- | --- |
| macOS 游戏库、窗口、平台输入 | [MangekyouApplication](../native/macOS/MangekyouMac.swift#L140)、[PlayerSession](../native/macOS/PlayerWindow.swift#L593) |
| 第一作的版本约束、菜单与绘制 | [FirstTitleProfile](../native/Sources/Titles/Title01/Core/FirstTitleProfile.swift)、[脚本机扩展](../native/Sources/Titles/Title01/Core/ScriptMachine+FirstTitle.swift)、[FirstLayerRenderer](../native/Sources/Titles/Title01/macOS/FirstLayerRenderer.swift) |
| 第二作的脚本规则、视频取样与绘制 | [脚本机扩展](../native/Sources/Titles/Title02/Core/ScriptMachine+SecondTitle.swift)、[SecondClip](../native/Sources/Titles/Title02/Media/SecondClip.swift)、[SecondLayerRenderer](../native/Sources/Titles/Title02/macOS/SecondLayerRenderer.swift) |
| 第三作的 V5 隔离运行时、快进与桌面会话 | [ThirdPlaybackClock](../native/Sources/Titles/Title03/Core/ThirdPlaybackClock.swift)、[ThirdMessageSkip](../native/Sources/Titles/Title03/Core/ThirdMessageSkip.swift)、[ThirdSession](../native/Sources/Titles/Title03/macOS/ThirdSession.swift)、[ThirdWindow](../native/Sources/Titles/Title03/macOS/ThirdWindow.swift) |
| iPad 入口、资源导入、运行会话 | [MangekyouPad](../native/iPad/MangekyouPad.swift)、[FourthRuntime](../native/iPad/FourthTitle.swift#L106) |
| 解析与单步执行 | [ScriptRepository](../native/Sources/MangekyouCore/ScriptRepository.swift)、[ScriptProgram](../native/Sources/MangekyouCore/ScriptProgram.swift)、[ScriptMachine.step](../native/Sources/MangekyouCore/ScriptMachine.swift) |
| 指令分派与候选状态 | [分派表](../native/Sources/MangekyouCore/ScriptMachine+Dispatch.swift)、[ScriptStep](../native/Sources/MangekyouCore/ScriptStep.swift)、[跳转与调用](../native/Sources/MangekyouCore/ScriptMachine+FlowInstructions.swift)、[读入对象](../native/Sources/MangekyouCore/ScriptMachine+LoadInstructions.swift) |
| 操作数与指令实现 | [只读求值](../native/Sources/MangekyouCore/ScriptRecord+Operands.swift)、[绘制](../native/Sources/MangekyouCore/ScriptRecord+Visual.swift)、[消息](../native/Sources/MangekyouCore/ScriptRecord+Message.swift)、[配置](../native/Sources/MangekyouCore/ScriptRecord+Configuration.swift) |
| 场景、图像与音频 | [状态与存储](../native/Sources/MangekyouCore/ScriptStorage.swift)、[场景投影](../native/Sources/MangekyouCore/ScriptMachine+Presentation.swift)、[图像配方](../native/Sources/MangekyouMedia/ScriptImageRecipe.swift)、[音频快照](../native/Sources/MangekyouCore/ScriptMachine+AudioSnapshot.swift) |
| 存档与恢复 | [调用帧](../native/Sources/MangekyouCore/ScriptMachine+SavedCalls.swift)、[线程](../native/Sources/MangekyouCore/ScriptMachine+SavedThread.swift)、[状态组装](../native/Sources/MangekyouCore/ScriptMachine+SaveAssembly.swift)、[事务](../native/Sources/MangekyouCore/SaveTransaction.swift) |
| 从存档继续 | [读槽](../native/Sources/MangekyouCore/ScriptMachine+SlotReader.swift)、[调用帧恢复](../native/Sources/MangekyouCore/ScriptMachine+ResumeExecution.swift)、[回放准入](../native/Sources/MangekyouCore/ScriptMachine+SavedReplayProfile.swift)、[等待及媒体回调](../native/Sources/MangekyouCore/ScriptMachine+SavedReplay.swift) |

查指令时先在分派表里找命令名和作用域。只依赖记录与存储的处理器放在 `ScriptRecord` 扩展，涉及跳转、等待、媒体或读档的处理器放在 `ScriptMachine+…Instructions.swift`。`step()` 按执行、标签进度、待处理存档操作、提交、记录轨迹的顺序处理指令。失败时保留停点和诊断。读档回放另有准入表，需核对恢复的状态能否满足该指令的前提。

## 本机研究与回放

本机具备研究宿主源码时，用 `MANGEKYOU_LOCAL_CLI=1` 启用 `mangekyou-script`。在 `MangekyouScript/` 下，`ScriptOptions.swift` 读取开关，`ScriptValueOptions.swift` 按用途解析带值参数，`ScriptOptionValidation.swift` 校验组合。`main.swift` 负责批次和报告，`ReplayPreparation.swift`、`ReplayStartup.swift` 准备资源并建立会话。`ReplaySession+Host.swift` 给出宿主推进顺序，`ReplaySession+SystemTasks.swift` 串联系统任务，`ReplaySession+TaskCapture.swift` 处理存档场景捕获。默认产品构建不依赖本机研究目录。

## 全系列目标架构

本页记录第四作的产品宿主实现。第五作目前由私有 macOS CLI 研究宿主调用共享 MangekyouCore 验证，尚未接入产品 UI 或标记为完整支持。系列导入、发行版与汉化识别以及引擎适配器的设计见 [全系列播放器目标技术架构](44-series-technical-architecture.md)。
