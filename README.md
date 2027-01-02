# Project Mangekyou

用 Swift 编写的《美少女万華鏡》系列非官方原生播放器，面向 Apple Silicon Mac。

## 第一作《被诅咒之传说少女》· macOS 正式版

支持日文原版目录直读、剧情快进、语音回放、存读档和鉴赏。简体中文需要匹配的补丁与本机播放配置，详见[第一作使用指南](native/Sources/Titles/Title01/README.md)。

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

准备 Apple Silicon Mac、macOS 14 或更新版本、Swift 6 工具链、FFmpeg 和合法持有的日文原版游戏。仓库提供播放器源码与测试，游戏、汉化补丁和本机播放配置需自行准备。

1. 在仓库根目录运行 `swift run --package-path native -c release Mangekyou`。游戏库默认使用 Apple Silicon 版 Homebrew 安装的 FFmpeg。
2. 在游戏库点击「导入游戏…」，选中**直接包含 `GameData/` 的游戏根目录**。保留原版目录结构，无需手动解包。
3. 核对导入的文件夹名，点击「启动」。游戏库的卡片仍显示第四作的副标题，实际运行的作品由目录内容决定。

游戏库会把 Mac 进度保存在「文稿」下的 `Mangekyou/`。游玩多部作品或已有其他作品的本机配置时，建议用下方命令为第一作单独指定存档目录。

### 指定游戏与存档目录

将 `MANGEKYOU_GAME_DIR` 设为游戏根目录，`MANGEKYOU_SAVE_DIR` 设为单独的可写目录。两个变量使用绝对路径，目录不能互相包含。确保终端可找到 `ffmpeg`。

```sh
mkdir -p "$MANGEKYOU_SAVE_DIR"
swift run --package-path native -c release Mangekyou \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --save-dir "$MANGEKYOU_SAVE_DIR" \
  --ffmpeg "$(command -v ffmpeg)"
```

第一作直读模式使用日文原版。已经配置好的双语版可在标题页通过「游戏 → 语言（独立存档）」切换语言。两个语言的存档、设置、已读记录和鉴赏进度分别保存。

## 系列支持情况

| 作品 | macOS 播放与验证范围 |
| --- | --- |
| [01 · 被诅咒之传说少女](native/Sources/Titles/Title01/README.md) | **正式版**。日文直读和简中配置均已验证快进至首组选项，支持 15 页、120 个普通存档位。 |
| [02 · 勿忘草与永远的少女](native/Sources/Titles/Title02/README.md) | 使用共用窗口。已配置的本机版可在标题页切换日文和简体中文。 |
| [03 · 神が造りたもうた少女たち](native/Sources/Titles/Title03/README.md) | 使用单独的 V5 运行时（`MANGEKYOU_RUNTIME=v5`）。四条路线通过静音加速与游戏内快进检查，正常速度整线游玩待验证。 |
| 04 · 罪と罰の少女 | 沿用通用游戏库入口和本机播放配置。 |
| [05 · 理与迷宫的少女](native/Sources/Titles/Title05/README.md) | A17 构建于 2026-12-27 在本机静音完成 K、R、M、KR 四条路线，从空档到结局、返回标题、正常退出及冷读系统档。 |

各作的验证范围独立。第一作本次验收未覆盖正常速度全程通关。播放器不支持直接导入 Windows 剧情存档，尚未验证与 Windows 版逐帧画面和混音一致。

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
