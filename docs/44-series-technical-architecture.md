# 全系列播放器目标技术架构

下图描述拟建架构。当前实现见 [代码架构](41-code-architecture.md)。

```mermaid
flowchart TB
    Sources["原版目录与可选汉化"] --> Scan["只读扫描与版本识别"]
    Scan --> Choice["匹配并显式选择汉化"]
    Choice --> Library["游戏库与安装身份"]
    Library --> Prepare["资源准备与覆盖解析"]
    Library --> Registry["作品描述与引擎适配器"]
    Prepare --> Session["原生运行会话"]
    Registry --> Session
    Session <--> Save["按安装隔离的存档"]
    Session <--> Mac["macOS CLI 与平台宿主"]
    Prepare --> Bundle["iPad 校验导出"]
    Bundle --> Pad["iPad 平台宿主"]
    Pad <--> Session
```

安装身份由作品、原版发行版指纹和可选汉化指纹决定。来源路径可重新关联。资源先暂存并校验后发布，所选汉化只覆盖清单中列出的逻辑路径。旧档仅在发行版和汉化归属可核实时关联，保留原文件。

第五作的五份 v11 样本中，同一逻辑场景可来自三个归档。只有 data8 的选择参数和展开后的指令长度与槽内记录精确一致。恢复会话应使用已归属安装的脚本版本，并在摘要、参数或调用目标不一致时保留存档及诊断。真实只读回放已在一份存档的候选恢复会话中验证普通点击与自动播放各推进一条对白。 [第五作样本与回放记录](../private/series-04-05/fifth-native-progress.md)

会话接口承接输入、时钟、场景、媒体回执和存读档。第四作作为首个适配器，第二作验证接口能否支撑真实执行。未支持的指令保留来源定位和失败原因。体验对照在相同发行版、语言及场景下核对事件顺序、画面布局、媒体同步及交互结果，报告注明实测范围。

研究模式开启 `--source-visits` 时，运行摘要额外记录本次加载的脚本根文件和包含文件身份（相对路径与 SHA-256），最多 1,024 项并显式给出截断标记；不包含脚本文字。它与已执行来源访问分开，可区分“已加载但未执行”的模块。


## 第五作命令行原生核进度

共享 `MangekyouCore` 已支持第五作真实脚本路线所需的有限直接调用参数候选和活动调用者标签解析。静态分析显示第五作 helper 会从 `ParamStr[0]` 读取图像定位名称；实验核仅在直接调用的 ASCII 裸标识符未绑定时保留其字符串。活动调用者解析只检查当前栈中的唯一标签，不搜索整个资源目录。

资源冲突现可用 CLI `--source-selection-manifest` 显式绑定：manifest 必须携带 catalog SHA-256，且每条选择的逻辑路径、来源文件和来源 SHA-256 都须精确匹配 catalog；上限为 512 条。报告输出 manifest 摘要、摘要哈希和状态，显式来源选择不构成原版挂载优先级证据。短真实 catalog 回放 `fifth-selection-manifest-smoke-r3.json` 记录 97 项选择；完整 M 路线 `fifth-sat-main-choice300-manifest-route.json` 使用同一清单到达标题就绪，确认清单选择贯穿该候选路线。原版 dataN 挂载优先级仍 `not_tested`。

实验报告 `fifth-choice17k-r10-00.json` 记录 17,000 次点击后的正常输入等待。基线 r12/r13 与第 11 次选项改为索引 0 的替代路线曾在 `imoscripter_custom.s` 第 628 行以 `unresolved_same_file_target` 停止。进一步核验发现，同文件第 700 行有相同标签字节，但声明末尾带一个 UTF-16LE 制表符；本机解析器保留该制表符时，不带空白的标签入口无法解析，带制表符入口则能进入第 701 行。共享 `MangekyouCore` 现对标签标识符末尾 ASCII 空格/制表符执行一个 `inferred` 候选归一；合成回归 `testTrailingHorizontalLabelPaddingCandidateResolvesDirectSub` 覆盖直接调用。原版静态派发器 `FUN_006bc330` 将 `self` 目标交给当前上下文标签表查询，但尚未证明原版如何清理标签声明空白。

固定 EXE SHA-256 `769b434e98c99ae559a143014fdfad84a1a0a51c9f6e9c54e6945beaace4fa10` 的 Ghidra 12.1.4 伪码在对象类型 0x16 的 `FUN_006e773c` 中含打包指令码 `0x746173`：分支求值三个整数、选择有符号中位数、清理结果槽并写入 `ResultInt`。共享 `MangekyouCore` 实现对应三参数候选，动作标记为 `sat_median_candidate`；将该对象类型绑定到第五作当前上下文仍属 `inferred`。

真实资源回放 `fifth-sat-strict-return4-route.json` 与末次选项改为 1 的 `fifth-sat-alternative-final-choice-route-r2.json` 均通过 `--require-route-return`，`routeTitleReady=true`、`phase=waitingForEvent`，终点为 `data7.pack/script/title/main.s` 第 39 行。两次都访问 123 个脚本源、48 个场景脚本（`k00op_01.s` 至 `k22_01.s`），最后访问 `k22_01.s` 第 737 行；均消费 11 个选项、20,000 次点击中的约 18,000 次，标题五按钮均 enabled。两份目标 `imoscripter_custom.s` 报告的 554 个覆盖行及执行数一致，尚无证据证明末选变化进入不同结局。替代回放使用私有[最高包号候选清单](../private/series-04-05/fifth-highest-pack-candidate-selections.json)，对 97 个冲突逻辑路径选最高编号 `dataN.pack`；这仅为 `inferred` 候选，因为原版高低槽搜索已由静态分析证实，但 `dataN` 到槽位的对应未验证。两份报告均是 `inferred`，原版行为等价、其他选择与结局、存读档、鉴赏、视听同步、iPad 和 PC 对照仍 `not_tested`。

另一个主线输入 `[1,0,1×9]` 的 `fifth-sat-first-choice10-extended-route.json` 同样消费 11 项并返回标题，覆盖 K00–K22；与 `[1×11]` 相比，554 个目标覆盖行计数和 sourceVisits 行跨度完全相同。该结果确认不同的前两项选择输入可到达同一候选就绪状态，尚未给出不同结局证据。

首选改为 0 后，精确输入 `[0,1]` 和 `[0,0]` 两次均消费两个选项并严格返回标题，分别执行 37,004,518、36,945,653 步。两次都访问 18 个场景脚本，包含 `krroute`，末次访问 `kromake_02@.s` 第 5,362 行后回到标题；目前可确认相同路径上的两种选项输入均完成，尚不能证明它们形成不同结局。两份报告仍为 `inferred`，媒体解码不代表可听播放，原版同步及 PC 对照仍为 `not_tested`。

选择 `[1,1,0,0]` 的 manifest 版严格回放 `fifth-sat-main-choice300-manifest-route.json` 执行 61,215,467 步、消费四项并返回标题。sourceVisits 记录 57 个脚本、15 个场景脚本，第三项分支后经过 `mroute`，末次访问 `moyokaend.s` 第 3,096 行后抵达标题等待。报告为 `inferred`。它扩大了候选分支覆盖，但尚未验证 PC 端结局语义、音画同步和完整游戏兼容性。私有媒体供给器保留单阶段 256 项/128 MiB 上限，并将累计界限设为 2,048 项/1 GiB；原版包仅只读，资源摘要通过固定上游解析器复核。

v11 存档边界报告现逐类型列出当前机器匹配状态。采用 data8 保存兼容场景与 data7 公共脚本的[隔离 catalog](../private/series-04-05/fifth-save-v11-data8-boundary-catalog.json)后，游标歧义已消除：返回位置候选为 `data8.pack/scenario/本編/k01_01.s` 第 8,701 行，标记 `inferred`。20 个内置身份 `verified`，另 7 个只有 `inferred` opaque identity-only 候选，不带方法语义；timer 与空图像池隔离检查通过。`unstagedGlobalObjectArrayCount=0`，但 `isolatedStorageIssue=save_global_builtin_identity_only_candidates` 仍阻止直接边界采纳；该边界报告继续在 `save_restore_slot_version_unsupported` 停止。详见[data8 边界回放](../private/series-04-05/fifth-save-v11-data8-boundary-direct-r3.json)。

### 第五作动画资源与标题读档边界

第五作的 ABMP 元数据使用 `abdata15 → abmotion12 → ablayer25`。固定原版 EXE SHA-256 `769b434e98c99ae559a143014fdfad84a1a0a51c9f6e9c54e6945beaace4fa10` 的 Ghidra 12.1.4 静态证据定位到读取器 `0x5b79dc`、`0x5b5c10` 和 `0x5b5084`；`ablayer25` 按 0x1cc 字节键步幅读取。共享求值器 `0x5adea4` 按同一步幅访问键并从 +4 读取类型字节；帧处理例程 `0x59ee58` 访问 +0xd0、+0xd4、+0xd8、+0xdc 时钟字段。私有有界解析覆盖上限为 128 个动作、4,096 个图层和 4,096 个键；0×0 画布输入保留为未知，不从容器名推断尺寸。

两份私有标题资源容器经固定 qlie commit `531694715df21a9940578f4319d246ac8aa794de` 完整消费：动作/图层/键数量分别为 39/89/392 与 12/16/64。`tools/abmp_probe.py` 输出结构候选，`tools/image_recipe.py` 将已有字段生成候选动作和时钟时间线；未知绘制类型、完整原版动画语义和逐像素等价仍为 `not_tested`。研究回放 `fifth-v11-data8-save-adoption-candidate-r38-data7-page0.json` 在 `SaveData0.svd` 正常读档流程中选槽并确认，边界报告 `globalImageIdentityIssue=null`，因此本轮消除了之前的全局图像身份缺口；这不表示画面已与 PC 原版验收。

系统读档子任务原先未继承宿主的直播放声容量和锁定时间。`startSystemLoadTask()` 现继承这两项配置，定向回归 `testSystemLoadTaskInheritsHeadlessDirectSoundCapacityAndLock` 通过。r38 报告显示保存的 15 项 `dsnd` 数组与子任务 `expectedCapacity=15` 匹配，身份检查为 `verified`，`unstagedGlobalObjectArrayCount=0`。

r46 只读回放已越过 r38 的 `save_restore_execution_state_unsupported` 停点。读档槽选择与确认成功，`candidateReadiness.eligible=true`、`isolatedCallFrameStatus=inferred`，且 `experimentalAdoptionIssue=null`。初次采纳时，会话在 `data7.pack/avg/avgsystem_select.s` 第 101 行等待选项，执行步数为 0。七个内置对象仍只有身份候选，整体恢复为 `inferred`。

按钮文本候选报告有 18 条，其中 14 个启用按钮的第二文本槽与主槽长度、SHA-256 完全一致，游标覆盖完整主槽；V11 只在这一精确重复形态下按第一槽恢复文本，并把该映射标为 `inferred`。4 个禁用按钮仍为 `unsupported`，没有参与采纳门槛。[ScriptStorage.swift](../native/Sources/MangekyouCore/ScriptStorage.swift) 保留原 189 字节文本记录和两份原始字符串；对已保留文本或布局执行修改时转为有界规范写入。回归 `testV11ButtonTextDuplicateCandidateRequiresExactFullBufferCopy` 只确认边界条件，不证明原版第二槽语义或像素等价。

r47 至 r52 记录了选择等待处未消费的通用按钮和点击预算。后续回放通过明确的剧情选项推进。公共消息回调会在不同对白间复用，续玩检查同时对照场景访问位置和可见对白摘要。

此前 `bmat` 诊断曾在动态模式处硬停。后续真实脚本扫描发现其格式是输入路径加精确 ASCII 数字模式，核心只接受有界 `[0-9]+` 模式；未知模式继续停止。它让这条读档菜单路径前进，不代表通用正则实现或原版 matcher 执行等价。Ghidra 的 `0x6afc67` 查询仍为 `not_in_procedure`，指令不可解码且 xrefs 为空；已定义字符串搜索不覆盖 packed/undefined 字符串，原版 matcher 的覆盖范围仍为 `not_tested`。

共享解释器与报告校验器的 step ceiling 已提高至 128,000,000，以便在 96m 处继续已确认的长路线；具体回放另限 host iteration 与 20 分钟 wall time。最新严格返回回放耗时约 15 分钟、执行 100,631,114 步，证明可在有界预算中到达标题就绪门槛，但也显示端到端路线验证成本较高。完整兼容性仍为 `not_tested`。详情见[第五作私有研究进度](../private/series-04-05/fifth-native-progress.md)。


`list.txt` 实际单行最长 17,536 UTF-8 字节，列表行/结果值预算调整为 32 KiB，并以合成用例覆盖读取、拆分与 ParamStr 传递；文件、行数、处理时间和总字符串预算保持有界。album-mode 主脚本探针现能越过列表与 ABMP 配方，随后在 albummode/main.s 第 141 行因 #SysEffectSpeed 未初始化而以 undefined_or_unbound_scalar 停止；config/value.s 中有该字段的检查/读取/赋值引用，但独立入口未执行配置引导。从 startup 请求 album 时，Extra 标题按钮状态仍为 lock byte=1，目标入口不可用。详细状态与脱敏证据见第五作本机研究记录。

研究 CLI 在标题读档事务采纳候选并完成音频准备后，才对恢复会话执行 Auto 帧采样。r103 的模式 0 来自首轮宿主调用，当时标题读档子任务尚未执行。r104 的采样与读档后的模式 2 一致。r107 等到 Auto 按钮可用并运行原脚本回调，再交还宿主处理音频流交换。它与 r106 的普通点击都推进到同一场景位置和可见对白摘要。SaveData9 的 Auto 锁保留，音频流交换的证据限本机静音回放。存档写回、完整分支、鉴赏及 PC 视听对照仍为 `not_tested`。 [第五作私有研究进度](../private/series-04-05/fifth-native-progress.md)

存档引用的 JPEG 使用 ImageIO 解码至不透明位图，再通过共享模糊滤镜。原版静态派发器在复制已解码位图后运行滤镜。r108 中，SaveData1 校验整文件摘要和滤镜参数后通过候选采纳，报告 `experimentalAdoptionValidatedImageFilters=1`。本机像素转换与 PC 原版对照仍为 `not_tested`。 [共享栅格处理](../native/Sources/MangekyouMedia/ResourceImage.swift)

列表名称比较属于会话配置。恢复执行状态时沿用宿主显式选择的语言环境。r111 使用 `ja_JP` 候选配置，使 SaveData1 在曾停止的 `include_route.s` 第 298 行完成两次查询，再消费两次普通点击并停在可见对白。Windows 列表排序等价为 `not_tested`。 [恢复会话构造](../native/Sources/MangekyouCore/ScriptMachine.swift)

[OpenSpec 技术设计](../openspec/changes/support-series-library/design.md) · [实施任务](../openspec/changes/support-series-library/tasks.md)
