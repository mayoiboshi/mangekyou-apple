# Project Mangekyou · macOS 原生播放器研究

面向 Apple Silicon Mac 的 Swift 播放器研究，针对第四作《美少女万華鏡 -罪と罰の少女-》。

**本项目仅供学习与技术研究。仓库及应用不提供任何游戏资源**，包括游戏本体、安装包、剧本、图像、音频、视频、密钥、存档或完整提取结果。运行时请使用自己合法持有的本机原版资源。本项目自有源码和文档采用 [MIT](LICENSE)，第三方依赖及原作资源各自适用原有条款。

已在 Mac 上验证主线分支抵达结局并返回标题、CG 鉴赏、回想与音乐播放，以及普通、快速和自动存读档。Mac 错误恢复扩展可将最后一个安全等待点写入 `ExceptionBackup.svd`。Windows 原版剧情槽导入不在验收范围。原版引擎逐帧等价、部分标题动画和画布外演出细节仍待验证。[验收记录](docs/40-feature-milestones.md)

## 构建与启动

需要 Apple Silicon、macOS 14 或更新版本、Swift 6 工具链和 Python 3.10 或更新版本。运行播放器需要本机 FFmpeg。构建不读取游戏数据。

```sh
python3 tools/build_native.py --configuration release
open build/Mangekyou.app
```

### 首次启动的本机输入

- 游戏目录指包含 `GameData/` 的目录。播放器和研究工具只读原版目录。
- 回放配置目录内需有 `summary.json`、`combined-catalog.json` 与 `image-recipe.json`，且内容应与本机版本匹配。纯净克隆没有可直接游玩的配置，构建程序也不会从原版目录自动生成完整配置。
- 游戏资源副本必须按配置的相对路径放置。在应用的「载入本地回放配置」中选择资源、副本对应的回放配置和原版目录，并指定独立存档目录。按需缓存方式见下文，可从空资源缓存开始。

### 命令行

也可直接启动应用产品：

```sh
swift run --package-path native -c release Mangekyou \
  --assets-dir "$MANGEKYOU_ASSETS_DIR" \
  --replay-dir "$MANGEKYOU_REPLAY_DIR" \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --save-dir "$MANGEKYOU_SAVE_DIR" \
  --ffmpeg "$MANGEKYOU_FFMPEG"
```

路径变量由使用者设置为本机绝对路径。若 Homebrew `ffmpeg` 已安装，可省略 `--ffmpeg`。

开发环境可在启动命令中加上 `--resource-provider "$PWD/tools/supply_replay_resource.py"`，让播放器按需补齐回放清单中已固定摘要的脚本和媒体副本。此模式需要项目的 Python 虚拟环境与锁定上游解析器，资源副本目录须位于项目的 `private/` 下。可以使用空的资源副本目录启动，回放清单仍需预先准备。

已有本地回放时，先设置 `MANGEKYOU_GAME_DIR` 和 `MANGEKYOU_REPLAY_DIR` 为本机绝对路径。以下命令创建独立试玩目录并启动。命令核对原版配置摘要，在指定的新目录中准备空资源缓存、存档目录及运行所需的回放文件。

```sh
mkdir -p private
python3 tools/prepare_local_replay.py \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --profile-dir "$MANGEKYOU_REPLAY_DIR" \
  --output "$PWD/private/local-playback" \
  --player "$PWD/build/Mangekyou.app/Contents/MacOS/Mangekyou"
```

同一套本机资源可先用 `--game-dir`、`--profile-dir` 和 `--register-profile` 登记一次回放配置。之后准备新的试玩目录时可以省略 `--profile-dir`，工具按原版配置和九个归档的文件摘要精确查找本地登记。

如需登记新版回放配置，可将登记命令的 `--register-profile` 改为 `--update-profile`。新版只用于之后新建的试玩目录，已建立的试玩目录继续使用自己的配置与存档。

继续上次试玩时复用相同的资源缓存和存档：

```sh
python3 tools/prepare_local_replay.py \
  --game-dir "$MANGEKYOU_GAME_DIR" \
  --resume "$PWD/private/local-playback" \
  --player "$PWD/build/Mangekyou.app/Contents/MacOS/Mangekyou"
```

也可追加 `--ffmpeg /绝对路径/ffmpeg`。

## 存档与读档

- 播放器的普通槽、快速槽和自动档写入独立的 `--save-dir`。游戏中的快速存读档入口使用同一目录的快速槽。
- 启动 Mac 播放器时可追加 `--recover-autosave AutoSaveData1.svd`，随后在窗口中确认读取指定自动档。
- 使用 `mangekyou-script` 做命令行诊断时，可指定 `--quick-load --load-task-confirm yes`，或指定 `--recover-autosave AutoSaveData1.svd --load-task-confirm yes`。将确认值改为 `no` 可验证取消流程。
- 启动时发现 `ExceptionBackup.svd` 会显示恢复确认。Mac 专用错误扩展仅在已有可写存档配置和安全等待点时创建恢复档。
- 详细限制、错误处理和复现参数见[功能里程碑](docs/40-feature-milestones.md)。

## 开发验证

```sh
python3 -m unittest discover -s tests -v
swift test -c release --package-path native
.venv/bin/python tools/verify_upstream.py
```

本机研究依赖的安装步骤见[研究索引](docs/README.md)。上游解析器版本和摘要固定在 [`docs/upstream-lock.json`](docs/upstream-lock.json)。`THIRD_PARTY.md` 记录依赖及许可证边界。

## 证据与数据

- `reports/p0/` 保留已脱敏的 P0 基线。`reports/p1/` 只放可公开的元数据摘要。
- 完整回放、原始字节范围和受限研究副本放在 Git 忽略的 `private/`。
- 不提交商业资源、剧本正文、CG、音频、密钥或完整提取结果。
- 项目范围和证据状态规则见 [`docs/00-project-scope.md`](docs/00-project-scope.md)。
