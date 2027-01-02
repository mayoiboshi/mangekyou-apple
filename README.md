# Project Mangekyou

用 Swift 编写的《美少女万華鏡》系列非官方原生播放器，面向 Apple Silicon Mac。

## 用一个应用管理多作

在仓库根目录运行 `./scripts/build-macos.sh`，双击 `build/Mangekyou.app`。也可用 `swift run --package-path native -c release Mangekyou` 打开同一个游戏库。需要 macOS 14 或更新版本、Swift 6 工具链和本机 FFmpeg。

1. 点击「导入游戏」或直接拖入文件夹。可以多选含 `GameData/` 的原版目录，也可以选择它们的共同上一级。合集只检查第一层，最多 256 个子目录。
2. 游戏库根据配置和启动脚本识别已核对的 01–05 版本，按作排序。文件夹名字可以自行更改。导入只记录位置，不复制原版文件。
3. 点击「开始游戏」。未找到 FFmpeg 时，在窗口底部选择已安装的 `ffmpeg`。第三作使用 V5，首次使用需关联与这份原版目录匹配、已配置好的第三作 Mac 播放器。

可在每行的「…」中重新定位、在访达中显示或从游戏库移除。重复导入会保留原目录。移除记录不删除游戏和存档。关闭内置播放器窗口即可返回游戏库。新存档按作保存在「文稿」的 `Mangekyou/TitleNN/` 下，第一作的简中进度另存。已有旧版进度请保留原存档目录，使用快捷应用指定过存档位置时仍可沿用该快捷方式。

如果想在本机预先填入目录，可运行 `./scripts/build-macos.sh --library "$COLLECTION"`，也可在 `--library` 后列出多个目录。此选项仅在首次打开时导入，生成的应用含本机路径，请勿分发。无参数构建不写入游戏路径。

## 第一作《被诅咒之传说少女》· macOS 正式版

直接选择原版游戏文件夹即可游玩。支持日文原版和匹配的简中补丁，无需手动解包或生成回放配置。快进、语音回放、存读档和鉴赏的操作见[第一作使用指南](native/Sources/Titles/Title01/README.md)。

<table>
  <tr>
    <td width="50%"><img src=".github/images/title01-menu.webp" alt="第一作在 macOS 上运行的日文标题菜单"></td>
    <td width="50%"><img src=".github/images/title01-dialogue.webp" alt="第一作在 macOS 上运行的简体中文剧情，对白和右下角工具栏"></td>
  </tr>
  <tr>
    <td align="center">日文原版 · 标题菜单</td>
    <td align="center">简体中文 · 剧情画面</td>
  </tr>
</table>

按住 <kbd>Ctrl</kbd> 快进，松开或遇到选项时停止。滚轮向上或双指上滑可查看历史对白。滑到最新一条后，再向下滑一次即可回到剧情。

### 开始游玩

准备 Apple Silicon Mac、macOS 14 或更新版本、Swift 6 工具链、FFmpeg 和合法持有的第一作完整安装目录。游戏和可选的简中补丁需自行准备。

按上方步骤导入完整的第一作目录，确认第 01 作显示「被诅咒之传说少女」。请保留目录内的配套文件，仅复制几个 `.pack` 文件可能无法启动。

安装了匹配的 `GameData/data8.pack` 后，新的存档目录首次启动默认使用简体中文。要切换语言，返回标题页，在「游戏 → 语言（独立存档）」中选择。可用「游戏 → 在访达中显示当前存档」查看实际存档位置。

### 指定游戏与存档目录

将 `MANGEKYOU_GAME_DIR` 设为游戏根目录，`MANGEKYOU_SAVE_DIR` 设为单独的可写目录。两个变量使用绝对路径，目录不能互相包含。确保终端可找到 `ffmpeg`。

```sh
mkdir -p "$MANGEKYOU_SAVE_DIR"
swift run --package-path native -c release Mangekyou \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --save-dir "$MANGEKYOU_SAVE_DIR" \
  --ffmpeg "$(command -v ffmpeg)"
```

第一作可在命令末尾加 `--language jp` 或 `--language zh`。日文进度保存在所选存档目录，简中进度独立保存在其中的 `Title01-zh-Hans/`。想要双击直达标题，可[生成指定目录的本机快捷应用](native/Sources/Titles/Title01/README.md)。

## 系列支持情况

| 作品 | macOS 播放与验证范围 |
| --- | --- |
| [01 · 被诅咒之传说少女](native/Sources/Titles/Title01/README.md) | **正式版**。日文和简中均已从游戏目录直读并快进至首组选项，支持 15 页、120 个普通存档位。 |
| [02 · 勿忘草与永远的少女](native/Sources/Titles/Title02/README.md) | 游戏库支持日文直读。单独配置的本机版可在标题页切换日文和简体中文。 |
| [03 · 神が造りたもうた少女たち](native/Sources/Titles/Title03/README.md) | 游戏库可识别原版并关联独立的 V5 播放器（`MANGEKYOU_RUNTIME=v5`）。仅有原版目录无法在通用播放器内启动。 |
| 04 · 罪と罰の少女 | 优先使用匹配的本机回放配置，也可从已识别的原版目录直读。 |
| [05 · 理与迷宫的少女](native/Sources/Titles/Title05/README.md) | A17 构建于 2026-12-27 在本机静音完成 K、R、M、KR 四条路线，从空档到结局、返回标题、正常退出及冷读系统档。 |

各作的验证范围独立。第一作本次验收未覆盖正常速度全程通关。播放器不支持直接导入 Windows 剧情存档，尚未验证与 Windows 版逐帧画面和混音一致。

### iPadOS 开发版

[平板使用与构建指南](native/iPad/README.md)介绍了如何在 iPadOS 17 或更高版本导入原版目录。第一作支持日文及匹配的简中补丁，内置 Ogg、Vorbis 和 Theora 解码，运行时无需转码或安装外部播放器。游戏库和导入保留 iPadOS 界面，游戏内菜单使用原版脚本和素材。真机已检查存读档、设置、历史、鉴赏入口和音乐控制。全路线、解锁后的鉴赏内容和完整音画一致性仍待验证。

平板游戏库能识别 01–05 的已核对目录。第四作保留原有的预处理资料入口。其他作品尚未接入平板直读播放。

## 构建与测试

构建和自建样本测试无需游戏资源。

```sh
swift build --package-path native -c release --product Mangekyou
swift test --package-path native -c release
```

### 使用已有回放配置

若已有匹配的资源副本和回放配置，可在前面的游戏与存档路径之外，指定 `MANGEKYOU_ASSETS_DIR`（资源副本）、`MANGEKYOU_REPLAY_DIR`（含 `summary.json`、`combined-catalog.json`、`image-recipe.json` 的配置目录）和 `MANGEKYOU_FFMPEG`（FFmpeg 可执行文件）。以下命令沿用通用播放器的配置方式。

```sh
swift run --package-path native -c release Mangekyou \
  --assets-dir "$MANGEKYOU_ASSETS_DIR" \
  --replay-dir "$MANGEKYOU_REPLAY_DIR" \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --save-dir "$MANGEKYOU_SAVE_DIR" \
  --ffmpeg "$MANGEKYOU_FFMPEG"
```

原版游戏目录只读。普通、快速和自动存档写入所选存档目录，Mac 错误恢复使用 `ExceptionBackup.svd`。可在菜单栏「音频」调整总音量或静音。

## 许可与资源

本项目仅供学习。自有代码与测试采用 [MIT 许可证](LICENSE)。上方两张 Mac 实机截图仅用于展示播放器，画面中的游戏内容归原权利人所有，详见[第三方声明](THIRD_PARTY.md)。仓库不附带游戏本体、汉化补丁、原始素材、密钥、存档、私有配置或研究资料。
