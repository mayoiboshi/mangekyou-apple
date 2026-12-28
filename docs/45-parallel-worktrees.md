# 第三作与第五作并行开发

两条作品线共用一个 Swift 运行时。第四作《罪と罰の少女》用作回归基准，第三作《神が造りたもうた少女たち》和第五作《理と迷宮の少女》各用独立的 Git 工作树、构建目录、素材缓存和可写存档目录。

## 第三作分支合入主线后的构建

`codex/title-03` 合入 `e573ed4` 后同时保留两套存档、指令和宿主实现。SwiftPM 通用构建默认选择主线。使用 `MANGEKYOU_LOCAL_CLI=1` 的本地开发构建默认选择第三作，也可用 `MANGEKYOU_RUNTIME=v5` 或 `MANGEKYOU_RUNTIME=v11` 明确指定。两个版本应使用独立构建目录。第三作的本地 CLI 只在 V5 下启用。

各目标顶层保留第三作指令查询使用的文件名。`V11/` 下同名文件在主线构建时替换顶层文件。`V5/` 与 `V11/` 下的独有文件只供对应版本使用。其余顶层文件共用。新增同名文件或移动文件后应分别核对两套编译输入和测试。第五作原有冻结工具及补丁仍以第五作工作树为准。

## 复用评估

以 `ba8e391` 及其拆分前的本机工作区为样本。统计 `git ls-files` 已跟踪的 `native/Sources` 和 `native/iPad` 下的 Swift 物理行，含注释及空行，排除测试、构建产物和仅本机的研究宿主。

| 当前源码 | Swift 文件 | 物理行 | 可复用范围 |
| --- | ---: | ---: | --- |
| MangekyouCore | 49 | 29,714 | 脚本解码、模块解析、受限执行、资源身份、事务与证据定位。指令语义和存档格式逐作验证。 |
| MangekyouMedia | 7 | 4,092 | 图像解码、合成、滤镜和音频处理。资源配方、动画参数、音画同步逐作核对。 |
| macOS 宿主与 iPad | 7 | 12,837 | 平台输入、显示和播放接口可借用。现有导入、启动和部分 UI 绑定第四作，当前迭代使用 CLI。 |

两座共享库合计 **33,806 / 46,643 行，占 72.5%**。与基准提交比较，本机两库有 1,574 行新增、226 行删除。当前两库约 95.3% 的行可在旧基线中对齐。这两个数字描述架构和改动规模，第三作无需修改的运行行为比例仍为 `not_tested`。

### 两个实际安装的对照

| 实测项目 | 第三作 | 第五作 |
| --- | --- | --- |
| GameData 归档索引 | 9 个 3.0 包，10,269 项 | 10 个 3.1 包，13,477 项 |
| 去重后的脚本逻辑路径 | 158 条 | 192 条，与第三作同名 107 条 |
| 三个系统脚本的编码 | 无 BOM，CP932 判定为 `inferred` | UTF-16LE BOM，编码 `verified` |
| 本机 SaveData 下的剧情槽位 | 此安装未发现 `.svd`，有系统数据 | 此安装有 12 份 `.svd`，其中 5 份已有短程续玩证据 |

固定上游 `531694715df21a9940578f4319d246ac8aa794de` 的解析器已读取两作上述全部归档的索引，范围为 `verified`。现有取样包装器在第三作 3.0 包的额外输入处停止。抽样验证使用同一固定解析库，将该安装日文 EXE 作为只读字节输入，仅检查三个具名系统脚本。两作对应的 `startup.s`、`sysstartup.s` 命令名集合分别为 11/11 相同。第三作 `data7.pack/script/title/main.s` 的 45 个命令名中，36 个也出现在第五作对应文件。以上比较覆盖词法，运行语义需通过真实路径确认。

初次有界启动探针在第三作的 `GameData/System/config.txt` 报 `invalid_cp932_trail_byte`。后续启动、标题及剧情的核验范围见支持矩阵。日文 EXE 和汉化入口分别登记。两作的归档优先级、汉化覆盖关系、存档模板及系统数据身份均按安装验证。第五作继续验证 V11 写回、跨进程读档、分支和鉴赏。 [本机脱敏取样记录](../private/series-03-05/worktree-reuse-20261201.json) · [系列支持矩阵](43-series-support-matrix.md)

## 工作树与提交

| 分支 | 用途 |
| --- | --- |
| `codex/series-runtime-base` | 两树共同起点。含摘要绑定的资源选择、已加载脚本记录、受限列表与语言设置、媒体处理和对应合成回归。 |
| `codex/title-03` | 第三作 3.0 输入、版本识别、配置及引导流程。 |
| `codex/title-05` | 第五作的额外脚本语义、V11 读取与恢复、专属证据和回放。 |

用 `git worktree list` 查看本机实际路径，为两个开发会话分别选择对应目录。用下列命令核对当前分支和共同祖先。

```sh
git branch --show-current
git worktree list
git merge-base codex/title-03 codex/title-05
git rev-parse codex/series-runtime-base
```

两树分别写自己的 `private/`、`native/.build/` 和可写存档。通过 `--game-dir` 指定只读正版输入，通过 `--assets-dir` 指定本作已校验的素材副本。实际数据、上游源码、虚拟环境和研究宿主按本机约定准备。研究宿主与当前树的 Core、Media 一起编译。 [Swift Package](../native/Package.swift)

```sh
MANGEKYOU_LOCAL_CLI=1 swift build --package-path native -c release --product mangekyou-script
python3 -m unittest discover -s tests -v
.venv/bin/python tools/verify_upstream.py
swift test --package-path native -c release
```

在一条作品线上发现通用问题时，将共用修复和合成测试放在独立提交，再向另一条线移入该提交。作品指纹、资源选择清单、真实素材配方与存档版本适配留在各自作用域。改动 `ScriptMachine.swift`、`ScriptStorage.swift` 等共用文件时先协调具体方法，每次集成复验第四作原有路径及受影响作品的实际停点。
