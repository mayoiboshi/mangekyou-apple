# 第三作 macOS 播放器

第三作使用日文版《神が造りたもうた少女たち》的 V5 脚本与状态格式。SwiftPM 沿用 `MangekyouCore`、`MangekyouMedia` 和 `macOS` 三个目标。默认构建保留主线的 V11 运行时。第三作构建只编译本目录下对应模块和 [SharedSources.txt](SharedSources.txt) 中显式列出的共享文件，避免两个同名脚本机混编。

- [Core](Core/) 包含第三作的脚本执行、存档格式、状态及镜头、文字、音量和历史适配。
- [Media](Media/) 负责图像配方、视频纹理、转场和立绘合成。
- [macOS](macOS/) 提供原生会话、窗口、控件和本机存档页。四个公用宿主文件位于 [macOS 平台目录](../../../macOS/)。
- [测试](../../../Tests/MangekyouCoreTests/Title03/) 只在 V5 构建中使用。两组测试共用同名目标。

```sh
MANGEKYOU_RUNTIME=v5 swift build --package-path native -c release --product Mangekyou
MANGEKYOU_RUNTIME=v5 swift test --package-path native
```

源码构建不需要游戏文件。实际游玩需要本机应用包中的 `Third.json` 和 `ThirdMovies.json`、匹配的原版与已准备素材、运行清单及媒体工具。运行时只读游戏资源。个人进度放在第三作工作区的 `state/03/macOS/`，不要与 Windows 存档混用。游戏文件、运行配置、开发用命令行工具和存档均不随源码分发。
