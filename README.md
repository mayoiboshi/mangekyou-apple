# Project Mangekyou · macOS 原生播放器

本仓库包含面向 Apple Silicon Mac 的 Swift 播放器和系列作品的适配代码。第一、二、五作的 macOS 本机版共用标题页语言切换流程。各作单独校验本地数据，日文和简体中文分别保存进度。第四作《美少女万華鏡 -罪と罰の少女-》仍沿用通用游戏库入口。

第一作《呪われし伝説の少女》的本机配置、语言与操作说明见[第一作 macOS 播放器](native/Sources/Titles/Title01/README.md)。

第二作《勿忘草与永远的少女》的补丁、操作和进度说明见[第二作 macOS 播放器](native/Sources/Titles/Title02/README.md)。

第三作《神が造りたもうた少女たち》使用独立的 V5 运行时（`MANGEKYOU_RUNTIME=v5`），配置、构建和存档边界见[第三作 macOS 播放器](native/Sources/Titles/Title03/README.md)。本机已通过四条路线的加速与游戏内快进检查（设备静音）；正常速度整线游玩、Windows 存档互通及原版视听等价仍为未验证。

**第五作 macOS GUI 已在本机完成四条路线验收。** 2026-12-27，A17 构建的 K、R、M、KR 四线各从空档连续运行到结局，返回标题并正常退出，再用独立进程冷读系统档。测试时将最终输出静音。Windows 原版同时刻画面和混音仍待核对。

第五作的桌面构建、操作和存档说明见[第五作 macOS 播放器](native/Sources/Titles/Title05/README.md)。下方的通用游戏库和构建命令沿用第四作配置。

**本仓库仅供学习，发布项目源码和测试，不提供研究报告、研究复现资料或游戏资源。** 游戏本体、安装包、剧本、图像、音视频、密钥、存档及回放配置均需由使用者自行准备。项目自有源码采用 [MIT](LICENSE)，相关条款见[第三方说明](THIRD_PARTY.md)。

## 构建与测试

需要 Apple Silicon、macOS 14 或更新版本，以及 Swift 6 工具链。

```sh
swift build --package-path native -c release --product Mangekyou
swift test --package-path native -c release
```

构建与测试无需游戏资源。测试使用自建输入。

## 使用

打开播放器后，在游戏库选择「导入游戏…」，选中包含 `GameData/` 的原版文件夹。导入后点击「启动」，播放器会在独立窗口打开。开始游戏、存读档和鉴赏入口见 macOS 菜单栏的「游戏」，总音量和静音见「音频」。存档统一保存在 `~/Documents/Mangekyou/`。

游戏库需要已在本机安装、与原版文件匹配的回放配置和资源副本。应用会在后台读取本机配置，导入时只需选择原版文件夹。纯净克隆不含本机配置。

### 命令行启动

运行播放器需要本机 FFmpeg、合法持有的原版游戏目录，以及与该版本匹配的本机回放配置和资源副本。原版游戏目录是包含 `GameData/` 的目录。配置目录包括 `summary.json`、`combined-catalog.json` 与 `image-recipe.json`。本仓库提供播放器源码，首次游玩所需的回放配置和资源副本需要另行准备。

先将以下变量设为本机绝对路径：

- `MANGEKYOU_GAME_DIR` 为原版游戏目录。
- `MANGEKYOU_ASSETS_DIR` 为按回放配置路径放置的资源副本目录。
- `MANGEKYOU_REPLAY_DIR` 为本机回放配置目录。
- `MANGEKYOU_SAVE_DIR` 为单独的可写存档目录。
- `MANGEKYOU_FFMPEG` 为本机 FFmpeg 可执行文件。

```sh
swift run --package-path native -c release Mangekyou \
  --assets-dir "$MANGEKYOU_ASSETS_DIR" \
  --replay-dir "$MANGEKYOU_REPLAY_DIR" \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --save-dir "$MANGEKYOU_SAVE_DIR" \
  --ffmpeg "$MANGEKYOU_FFMPEG"
```

若安装了 Homebrew 默认路径下的 FFmpeg，可省略 `--ffmpeg`。播放器只读游戏目录，普通、快速和自动档写入所选的存档目录。Mac 错误恢复扩展使用 `ExceptionBackup.svd`。Windows 原版剧情存档导入不在支持范围内。
