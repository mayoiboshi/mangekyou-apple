# 系列支持矩阵

七个作品候选来自本机资料目录的只读目录核对。下表记录平台完整验收状态。发行版和汉化身份仍按安装组合核验。第四作现有静态行为见 OpenSpec 基线。

| 作品候选 | 角色 | macOS 完整验收 | iPad 完整验收 |
| --- | --- | --- | --- |
| 呪われし伝説の少女 | 主系列 | not_tested | not_tested |
| 忘れな草と永遠の少女 | 主系列作品之间发行的独立条目 | not_tested | not_tested |
| かつて少女だった君へ | 主系列 | not_tested | not_tested |
| 神が造りたもうた少女たち | 主系列 | not_tested | not_tested |
| 罪と罰の少女 | 第四作，回归锚点 | not_tested | not_tested |
| 理と迷宮の少女 | 主系列 | not_tested | not_tested |
| 美少女万華鏡異聞 雪おんな | 外传 | not_tested | not_tested |

后续按安装组合为每个平台记录导入、启动、完整路线与分支、存读档、鉴赏、文字与图层、转场和音视频同步。每项填写状态、证据类型及引用，分别记录 Apple 实测和 PC 对照。状态为 `verified`、`inferred`、`unsupported` 或 `not_tested`。

## 第三作兼容性探针

本机第三作的 9 个 `GameData/dataN.pack` 均为 `FilePackVer3.0`。固定上游索引实测 `verified`，共 10,269 条。三个指定系统脚本在提供已核对的本机日文 EXE 作为只读数据后，可用现有 Swift CLI 分词，CP932 编码判定为 `inferred`。带该安装原有配置的有界启动探针在配置读取处报 `invalid_cp932_trail_byte`。标题、剧情、汉化和存读档的第三作运行结果仍为 `not_tested`。 [复用评估与验证范围](45-parallel-worktrees.md)

## 第五作命令行验证

| 项目 | 状态 | 已核验范围 |
| --- | --- | --- |
| 摘要绑定的资源选择清单 | verified | CLI `--source-selection-manifest` 校验 manifest 所绑定的 catalog SHA-256、逻辑路径、物理来源和来源 SHA-256；短回放 `fifth-selection-manifest-smoke-r3.json` 记录 97 项选择且状态 `inferred`。完整 M 路线报告 `fifth-sat-main-choice300-manifest-route.json` 使用同一清单并以 `routeTitleReady=true` 返回标题。最高包号映射与原版优先级仍为 `not_tested`，全作兼容仍为 `not_tested`。 |
| 17,000 次 K20 后续路线 | inferred | 报告 fifth-choice17k-r10-00.json 消费全部 17,000 次点击和 11 次剧情选项（5 次预置未消费），执行 94,523,516 步后 phase=waitingForEvent、issue=null、stopReason=null；最后位置为 data7.pack/avg2/imoscripter_custom.s 第 516 行，来源访问记录包含 data9.pack/scenario/本編/k20_02@.s 第 2,880 行。原版 sub 参数静态分支、第五作 helper 的 ParamStr[0] 读取及先前未绑定名称报告支持此推断；该裸名称字符串映射仍未在原版执行中验证。不是结局或完整兼容，PC 对照为 not_tested。详见私有证据记录及[第五作研究进度](../private/series-04-05/fifth-native-progress.md)。 |
| K00—K22 路径与末选变化严格返回 | inferred | 候选标签空白归一及 `sat` 中位数候选后，`fifth-sat-strict-return4-route.json`（前十次索引 1、末次 0）、`fifth-sat-alternative-final-choice-route-r2.json`（末次改为 1）和 `fifth-sat-first-choice10-extended-route.json`（前两次 `[1,0]`，后续九次索引 1）均以 `--require-route-return` exit 0 返回标题就绪；均消费 11 个选项、访问 123 个脚本文件及 48 个场景脚本（`k00op_01.s` 至 `k22_01.s`），在 `k22_01.s` 第 737 行后到达 `title/main.s` 第 39 行。前两份目标覆盖报告的 554 个行计数相同；第三份与第一份的 554 个行计数和 sourceVisits 行跨度也完全一致。因此目前证明三种输入都可走到相同就绪点，尚不能声称它们形成不同结局。替代回放使用[最高包号候选清单](../private/series-04-05/fifth-highest-pack-candidate-selections.json)：97 个冲突逻辑路径选最高编号 `dataN.pack`，状态为 `inferred`，因为编号与原版槽位次序的映射未验证。报告状态仍为 `inferred`，`fullGameCompatibility=not_tested`；其他选择、存读档、鉴赏、视听同步和 PC 对照仍为 `not_tested`。详见[第五作研究进度](../private/series-04-05/fifth-native-progress.md)。 |
| K 路线两种前缀选择返回 | inferred | 固定选择 `[0,1]` 的 `fifth-sat-first-choice0-exact-route.json` 与 `[0,0]` 的 `fifth-sat-first-choice00-route.json` 均通过严格标题返回门槛，分别执行 37,004,518 与 36,945,653 步，消费两个选项并在 `title/main.s` 第 39 行等待事件。sourceVisits 均为 60 个脚本文件、18 个场景脚本，经过 `krroute`，最后场景位置为 `kromake_02@.s` 第 5,362 行；五个标题按钮可用。报告仍为 `inferred`，且两种输入共享同一场景文件与行跨度，不能据此推断为两个不同结局或 PC 等价。其他首选组合、存档/鉴赏和媒体对照仍为 `not_tested`。 |
| M 路线候选返回 | inferred | 严格回放 `fifth-sat-main-choice300-manifest-route.json` 使用选择 `[1,1,0,0]`，执行 61,215,467 步、消费 4 个选项并以 `routeTitleReady=true` 返回标题 `main.s` 第 39 行。访问 57 个脚本文件，其中 15 个场景脚本；路径经过 K06 后进入 `mroute`，最后访问 `moyokaend.s` 第 3,096 行、再返回 root。报告所载资源选择 manifest 有 97 项且状态 `inferred`；单条报告不能据此证明原版结局一致或视听同步。其他路线、存档、鉴赏和 PC 对照仍为 `not_tested`。 |
| album-mode 独立入口探针 | unsupported | album-mode 主脚本在 32 KiB 列表行上限与 99,594 字节列表加载后继续到 viewfunction.s，再于 albummode/main.s 第 141 行因 #SysEffectSpeed 未初始化而以 undefined_or_unbound_scalar 停止；config/value.s 有该字段的初始化引用，但独立入口未执行配置引导；fullGameCompatibility=not_tested。startup 标题菜单目标 album 报 title_menu_target_unavailable: @@!extra，按钮状态显示 lock byte=1、actionSelectionUnknown=true；未绕过该锁。鉴赏模式、解锁状态和 PC 行为均 not_tested。详见第五作本机研究记录。 |
| 真实资源开场及早期分支回放 | `verified` | 选择序列 `1,0` 固定回放完成 2,500 次推进输入；序列 `1,1` 固定复现 4,200 次，实测完成 4,700 次。修复路线参数后完成 5,200 次推进输入，在第 28,049,543 步正常等待。第四章脚本 `data9.pack/scenario/本編/k04_01.s` 回放最近一次切入该脚本的位置是第 15,033 行。随后完成 6,000 次推进输入，在第 32,615,066 步正常等待，最近一次切入第四章后续脚本 `k04_01a.s` 的位置是第 13,487 行。修复移动中重新定位的 `p4` 后完成 6,500 次推进输入，在第 35,335,518 步正常等待，最近一次切入 `k04_01a.s` 的位置是第 24,608 行。7,000 次回放进入第五章 `k05_01.s`，最近一次切入第 11,091 行，在第 38,251,019 步正常等待。8,000 次回放完成两次选择及全部推进输入，在第 43,485,901 步正常等待，最近一次进入 `k05_01.s` 第 33,944 行。9,000 次回放在第 48,545,713 步进入系统 stop callback 等待。10,000 次回放在第 53,662,934 步到达同一等待点，进入第六章 `k06_01.s` 第 27,996 行。11,000 次回放到达第六章首个 `Avg_Select` 两选项菜单，剩余点击输入 718 次，尚未选择。修复主机的选择触发顺序与 `ResultBtnInt` 写回后，12,000 次配置已消费第三个选项，推进到第六章第 44,064 行的第二个选择点。13,000 次同路配置消费四次索引 1 选择及全部点击预算；实验报告 `fifth-choice13k-route1111-resume90m-06.json` 记录 `phase=waitingForEvent`、70,218,813 步，最后访问第十章 `k10_02@.s` 第 4,341 行，`remainingMessageClicks=0`。15,000 次延长回放消费全部点击和 8 次索引 1 选择；报告 `fifth-choice15k-route1111-r3-04.json` 记录 82,706,327 步、最后访问第十五章 `k15_02@.s` 第 1,671 行，机器 `phase=waitingForEvent`、`issue=null`、`stopReason=null`、`remainingMessageClicks=0`，尚有 4 次剧情选择预置未消费。该实验报告状态为 `inferred`，只说明此输入序列抵达事件等待点；不是第十五章结束或全作结局。结局、完整分支、存读档、鉴赏、视听同步和 PC 实机对照仍为 `not_tested`，全作完整验收维持 `not_tested`。 |
| v11 原版存档读取 | `verified` | 五份本机原版槽均校验槽头、定位暂停脚本并解析完整状态流。Swift 和独立 Python 检查的末尾偏移一致，剩余字节为零。 |
| 第五作系统数据读取 | `verified` | 本机原版 `SystemData.dat` 校验并读取 63 个标量数组、1,315 个文件日志项和 450 个标签日志项。固定只读来源可由脚本通过 `sdat,l` 重载。 |
| v11 标题读档到恢复边界 | `inferred` | r46、r92、r107 从真实只读槽完成标题菜单选槽与确认，解析报告校验槽头并采纳候选执行状态。20 个内置对象身份为 `verified`，7 个仅有身份候选。r46 记录 14 个启用按钮按主副文本槽完全重复的形态恢复，原版第二槽语义仍待核对。 |
| v11 读档后普通点击 | `verified` | r106 对同一 SaveData0 采纳候选并选择同一剧情选项，额外发送一次普通点击。场景最后访问从 `krroute/k01_02@.s` 第 92 行推进到第 111 行，两块可见对白摘要均变化。两次都在同一个公共消息回调等待。证据限该只读 CLI 输入序列。 |
| v11 读档后自动播放 | `verified` | r107 在同一 SaveData0 路径触发 Auto 按钮。一次实时时钟采样执行脚本 `play`，静音观察器完成一次音频流切换，场景第 111 行及两块对白摘要与 r106 的普通点击对照一致。r93 的 SaveData9 记录 Auto 按钮被系统锁定。 |
| v11 JPEG 滤镜恢复 | `inferred` | r108 校验 SaveData1 引用的整份 JPEG 及保存的滤镜参数，`experimentalAdoptionValidatedImageFilters=1`，随后恢复到剧情选项等待。PC 解码和模糊效果的逐像素对照为 `not_tested`。 |
| 五份 v11 槽位短程续玩 | `verified` | r109 与 r111 合计覆盖 SaveData0、1、5、9、13。每份都从标题菜单确认读档，消费一次剧情选项与两次普通点击，并停在有可见对白的下一次事件等待。完成这条 SaveData1 路径需要保留会话显式选择的日文列表比较设置。 |
| v11 存档写回与 PC 原版对照 | `not_tested` | 读档续玩仅覆盖列出的路径。还需验收新写槽位的跨进程读回、覆盖写入、其余分支、鉴赏及实际音画同步。 |

[第五作本机研究记录](../private/series-04-05/fifth-native-progress.md)

[第四作基线规格](../openspec/specs/) · [全系列验收增量](../openspec/changes/support-series-library/specs/series-compatibility/spec.md)
