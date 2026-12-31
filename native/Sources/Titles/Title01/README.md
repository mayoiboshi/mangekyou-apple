# 第一作 · macOS 本机播放器

《呪われし伝説の少女》使用[共用窗口](../../../macOS/PlayerWindow.swift)。在已配置的本机版中，标题页的“游戏 → 语言（独立存档）”可以切换简体中文和日本語。切换会结束当前会话并返回目标语言的标题页。游戏中请先保存并返回标题。

## 目录与编译

[Swift Package](../../../Package.swift) 将本作文件编入现有的三个目标。第一作专用窗口启用 `TITLE01_DESKTOP`。

| 目录 | 目标 | 范围 |
| --- | --- | --- |
| [Core](Core/) | `MangekyouCore` | 版本与脚本位置校验、按钮和等待规则、读档后按键恢复、简中显示映射 |
| [Media](Media/) | `MangekyouMedia` | 标题画面帧索引、缩放与花瓣轨道、剧情视频的时长和帧率约束 |
| [macOS](macOS/) | `macOS` | 启动配置、独立进度、菜单音效、场景语音、立绘与菜单图层、键盘导航 |

每个会话单独持有 [FirstLayerRenderer](macOS/FirstLayerRenderer.swift)。共用宿主提供脚本状态和已校验的资源读取入口，第一作的渲染器维护标题帧和音乐列表文字缓存。两个语言版本沿用同一份脚本地址、命令与语音索引。

## 进度和操作

- 安装匹配的 `GameData/data8.pack` 补丁且已生成本机映射时，首次启动使用简体中文。之后使用上一次在标题页确认的语言。日文进度位于 `state/title01/player/slots/`，简中进度位于 `state/title01/player-zh-Hans/slots/`。两者分别保存存档、已读、设置和鉴赏进度。
- 在剧情中单击推进，空格隐藏或恢复对白，Tab 查看记录，Esc 打开设置。⌘S 和 ⌘L 打开存档和读档页。存档分 15 页，每页 8 槽。
- 音乐鉴赏中可以选曲、暂停、继续或定位。播放时第一次按 Esc 停曲，第二次返回标题。图册与回想按当前进度开放。

本机应用通过 `Playback01.json` 关联只读游戏目录、播放配置和媒体工具。[启动器](macOS/FirstLocalLaunch.swift) 与[汉化层](Core/FirstChinesePatch.swift) 核对配置、补丁和映射的版本。程序不运行原版或补丁的 Windows 可执行文件。游戏数据、翻译映射、播放配置、编解码工具与玩家进度均不随源码提供。
