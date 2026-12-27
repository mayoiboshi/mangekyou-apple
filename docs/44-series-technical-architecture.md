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

该替代输入现已在标题新开路径上按原生资源清单复跑。输入 `[1,0,1×9]` 消费 11 个选择、18,063 次对白推进，回到标题，并在 `k22_01.s` 第 737 行后停下。实际执行的 47 个场景脚本摘要均匹配固定来源。 [K 路线替代选择的真实回放](../private/title-05/reports/compat-r26/fresh-k-alternate-prefix-verified.json)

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


`list.txt` 实际单行最长 17,536 UTF-8 字节，列表行/结果值预算调整为 32 KiB，并以合成用例覆盖读取、拆分与 ParamStr 传递。独立探针在 `albummode/main.s` 第 141 行缺少配置字段 `#SysEffectSpeed`。从 `startup.s` 加载已核对的原版系统数据后，真实标题按钮序列可进入三个鉴赏菜单。已验证的操作范围见[系列支持矩阵](43-series-support-matrix.md)。

音乐鉴赏的 `soundmode/main.s` 第 301 行调用 `gsc` 查询滑条。宿主将命中已核对音轨的指针释放登记为滑条回调，并消费该次击点。SeekBar 回调继续由第 68 行的 `sk` 定位，VolumeBar 回调通过第 62 行更新增益。两首曲目均从坐标映射的时间点继续播放，音量滑条也确认了原脚本的增益换算。Windows 的边界命中与取整仍待对照。 [音轨命中与实际播放](../private/title-05/reports/compat-r16/music-pointer-verified.json)

CG 查看器当前资源目录的 `data7.pack` 与已支持的 `data8.pack` 查看脚本副本字节一致。输入处理对两条固定路径核验同一摘要及第 299 行的 `k2` 查询。CLI 在查看器等待期间按原脚本的输出遮罩绘制，保留图像和计数层。末页的 Theora 文件以 30 Hz 划分 1,349 个时间位置，共解码 1,195 帧。预览从实际帧时间戳选取对应或之前最近的画面，44 秒处取到时间戳 1318 的帧。 [脚本字节范围](../private/title-05/reports/compat-r17/album-view-source-evidence.json) · [缩放与视频画面对照](../private/title-05/reports/compat-r17/album-navigation-verified.json)

第五作的回想脚本在 `Replay_Function` 中保存当前页，调用剧情和回想结束例程后以原页码重建列表。CLI 核验当前选择的 `data7.pack/script/memorymode/main.s` 摘要，并在第 16 行的列表等待点继续派发真实按钮。第二页末项完成后可在同一会话打开该页另一项，后续可见对白与直接点开一致。 [回想脚本字节范围](../private/title-05/reports/compat-r18/memory-menu-source-evidence.json) · [同页重入与对照](../private/title-05/reports/compat-r18/memory-menu-replay-verified.json)

第五作第二十章的六个独立 Theora 视频使用每秒 30 帧，完整帧包计数分别为 360、420 或 540。共享读取器在 32 MiB 和 540 帧范围内核对逐页粒度位置、序号和结束标记。第 9 槽同一路径复跑后，74 次视频状态编码错误消失。这 74 次临时日志保存仍因图像别名的目标引用缺失而失败，两次回放均生成 129 个检查点。 [视频时长对照](../private/title-05/reports/compat-r26/theora-period-r172.json) · [检查点对照](../private/title-05/reports/compat-r26/checkpoint-comparison-r172.json)

AVG2 第 683 行从全局图像数组读取动态索引并给别名赋值。共享核心保留当次实际读取的索引，在生成 CalVal 检查点时核对读回的引用文本及目标句柄。第 9 槽相同输入下，检查点从 129 个增至 203 个，74 次图像别名保存失败全部消失，最终可见文字摘要和脚本位置一致。另有 11 次图像滤镜和 9 次镜头生成器保存失败。原版 V11 图像别名写入格式对照为 `not_tested`。[脚本范围](../private/title-05/reports/compat-r26/imgmoveobj-source-r172.json) · [检查点对照](../private/title-05/reports/compat-r26/image-alias-checkpoints-r173.json)

第五作两套对白脚本的语音结束回调分别位于 AVG 第 409 行和 AVG2 第 414 行。两个回调到下一个标签前的 1,152 字节相同。共享核心按文件路径、完整摘要和行号识别回调，读取脚本选择的语音声道。CLI 的实时观测及模拟语音等待复用这个入口。AVG 开场有实时回放，AVG2 的这项对照范围为静态字节。 [回调字节范围](../private/title-05/reports/compat-r26/voice-callback-r166.json) · [开场实时回放](../private/title-05/reports/compat-r26/shared-clock-voice-r165.json)

研究 CLI 在标题读档事务采纳候选并完成音频准备后，才对恢复会话执行 Auto 帧采样。r103 的模式 0 来自首轮宿主调用，当时标题读档子任务尚未执行。r104 的采样与读档后的模式 2 一致。r107 等到 Auto 按钮可用并运行原脚本回调，再交还宿主处理音频流交换。它与 r106 的普通点击都推进到同一场景位置和可见对白摘要。SaveData9 的 Auto 锁保留，音频流交换的证据限本机静音回放。 [第五作私有研究进度](../private/series-04-05/fifth-native-progress.md)

新游戏 Auto 的 headless 路线候选 r159 使用 6,626 次消息点击和两次选择索引 0，执行 36,909,970 步后通过严格标题返回检查，停在 `data7.pack/script/title/main.s` 第 39 行，报告 `issue=null`、`stopReason=null`、`routeTitleReady=true`，并记录 13 次 headless 语音完成。为通过该路线中实际遇到的资源边界，固定 qlie 上游只读核验了 9 个 ABMP 容器并登记 15 个逐项点名的 DPNG 脸图收据；图像配方仍是 `inferred`，动画语义、原版 Auto 计时、音频输出、剧情结局与 PC 对照均为 `not_tested`。此候选不改变整作兼容状态。 [R159 报告](../private/title-05/reports/compat-r26/new-game-auto-headless-window-choice00-nine-images-fifteen-faces-r158-24000-clicks-1280000ticks-40msteps-r159.json) · [私有研究进度](../private/series-04-05/fifth-native-progress.md)

存档引用的 JPEG 使用 ImageIO 解码至不透明位图，再通过共享模糊滤镜。原版静态派发器在复制已解码位图后运行滤镜。r108 中，SaveData1 校验整文件摘要和滤镜参数后通过候选采纳，报告 `experimentalAdoptionValidatedImageFilters=1`。本机像素转换与 PC 原版对照仍为 `not_tested`。 [共享栅格处理](../native/Sources/MangekyouMedia/ResourceImage.swift)

列表名称比较属于会话配置。恢复执行状态时沿用宿主显式选择的语言环境。r111 使用 `ja_JP` 候选配置，使 SaveData1 在曾停止的 `include_route.s` 第 298 行完成两次查询，再消费两次普通点击并停在可见对白。Windows 列表排序等价为 `not_tested`。 [恢复会话构造](../native/Sources/MangekyouCore/ScriptMachine.swift)

### 第五作 V11 写入边界

以固定 EXE SHA-256 识别 V11 槽，槽头验证和状态压缩流按 V11 使用明文反馈。真实槽的重新封装经 Swift 与独立 Python 读回逐字节对照，并通过标题选槽续玩。实况写入复用活动线程、CalVal、ValIdx、音频、画面与引擎尾部编码，按 V11 结构验证后发布。覆盖时仍检查目标摘要和槽头。 [实况菜单写入报告](../private/title-05/reports/compat-r05/overwrite-live.json)

原版静态写入链 `0x6a7b78 → 0x6a6620 → 0x6a62ec` 先保存镜头的当前、起始、目标姿态及其时钟，再写入版本 1 的变换记录。该记录保存位置、缩放、旋转与两组 4×4 矩阵。镜头指令 `p` 经 `0x6e0974 → 0x6a7c1c → 0x6a66fc` 更新姿态目标，`0x6a6970` 求值当前姿态并合成生成器结果。五份原版槽的矩阵都与无旋转的 1280×720 变换逐字节吻合，包含槽 1 的 115% 缩放。有效范围为这五份序列化样本。 [REA 镜头证据](../private/title-05/reports/compat-r04/v11-camera-rea.json) · [矩阵字节对照](../private/title-05/reports/compat-r04/v11-unrotated-camera-matrices.json)

Swift 已按上述结构解码 V11 镜头。更新系统尾部字段时逐项核对镜头姿态与矩阵。五份原档的隔离重写中，引擎尾部的镜头对象字节保持一致，所有改写槽都能从标题载入并继续对白。 [独立进程校验](../private/title-05/reports/compat-r04/tail-read.log)

首次对白之前的真实回放调用了镜头定位、运动、颜色和生成器指令。到存档点时镜头静止且生成器无有效输出。实况编码采样视觉时钟，保存过渡、色彩、生成器描述符和时钟。此处的新建、确认覆盖和跨进程续玩均为 `verified`。采样与 Windows 原版逐帧对照为 `not_tested`。 [镜头时钟静态证据](../private/title-05/reports/compat-r05/v11-clock-generator-rea.json) · [可见对白对照](../private/title-05/reports/compat-r05/visible-dialogue-verified.json)

第五作在空存档目录执行原版开场后，可以通过普通存档菜单发布首个 V11 槽及系统数据。独立进程读回时，存档对白及接下来两次推进均匹配连续回放。另一次实测从标题走完 KR 路线，返回标题后继续使用同一脚本会话触发原开始按钮。第二次开场停在原脚本的对白等待，推进四次所得脚本位置与可见对白匹配独立启动。 [空目录首次存读档](../private/title-05/reports/compat-r19/fresh-bank-first-save-verified.json) · [完整路线后重开](../private/title-05/reports/compat-r19/cold-kr-and-restart-verified.json)

沿第五作 M 路线续玩时，V11 普通槽恢复到原对白和调用上下文；仅提供该槽的目录也已实测续行。从此槽至结局没有后续剧情选择，CLI 在确认读档后仍可对返标题与重开执行检查。M 路线另以标题新开独立回放四处选择，经过固定 data8 场景并在同一脚本会话中重开。两个路径的下一局开场均与独立启动一致。 [M 路线实况存读档](../private/title-05/reports/compat-r20/m-checkpoint-and-ending-verified.json) · [新开 M 路线与重开](../private/title-05/reports/compat-r20/fresh-m-and-restart-verified.json)

读档时以槽内镜头姿态、起止位置、生成器时钟和已保存输出重建本机镜头状态。五个原版镜头对象在同一采样时刻的重编码逐字节一致。独立进程读取本机生成的槽 10，推进一条对白后再次覆盖。重启读入第二次保存并继续对白，停点和可见对白与连续运行对齐。 [原版镜头字节对照](../private/title-05/reports/compat-r05/camera-recover-originals.log) · [第二次读回对照](../private/title-05/reports/compat-r05/visible-dialogue-resave-verified.json)

原版 `0x67be57` 将行禁则保留宽度初始化为 1。文本预览与存档编码均在只有显式禁则表时补入该默认值。对没有自动折行、延续缩进或注音，且留有足够行末余量的单行，缩略图接受已完成的布局。KR 路线实况测试覆盖原版槽 0 续玩到第 80 次推进时的 `kwe` 短文字，以及新槽重启后两次对白。其他自定义折行条件沿用现有诊断。 [实况保存与续玩](../private/title-05/reports/compat-r14/kr-checkpoint-verified.json)

在槽 9 与 13 的隔离覆盖流程中，已恢复的系统按钮会保持当前音频提示关键帧。按照原版派发分支 `0x59ee58 → 0x59f9e8`，保持同一关键帧时仅推进保存时钟，新进入音频提示关键帧仍需独立派发。按钮写入保留通过范围和摘要校验的 V12 文本扩展字段，放在五段文本与计算出的按钮尾部之间。两槽覆盖后分别由独立进程续玩，均与对应的连续回放停在同一位置，两块可见对白摘要一致。每槽 18 段扩展字段的摘要及出现次数均一致。 [图层时钟回归](../native/Tests/MangekyouCoreTests/ResourceTests.swift) · [槽 9 验证](../private/title-05/reports/compat-r06/slot9-verified.json) · [槽 13 验证](../private/title-05/reports/compat-r06/slot13-verified.json)

会话内的快速保存和快速读档走各自的原版系统任务，共用普通槽的 V11 写入及恢复路径。首处对白分别新建和覆盖快速槽，独立进程通过确认后恢复并消费两次点击，两次都与普通槽 10 的隔离对照显示相同的对白并抵达同一停点。取消分支保留当前等待位置。 [快速槽回放对照](../private/title-05/reports/compat-r06/quick-cycle-verified.json)

对白日志使用会话的临时检查点环。第五作两个 AVG 路径的写入及返回指令通过全文件与字节范围摘要核对，写入复用 V11 线程、画面和镜头编码，将结果保存在内存。日志的恢复截图验证了临时槽可解析，并由原脚本结束系统任务后恢复主会话。写入按 UTF-16 游标将已显示文字和待显示队列存入同一主缓冲区，读回时按游标拆分。第五次推进后从日志跳转，落地时恢复优先级 1100、1105 的两层对白并匹配连续推进三次的对照。进一步推进一、两次也匹配相应的连续回放。 [临时写入源码范围](../private/title-05/reports/compat-r06/log-checkpoint-source-binding.json) · [真实跳转与连续回放](../private/title-05/reports/compat-r07/log-jump-message-queue-verified.json)

从 KR 普通 V11 槽重启后，实际脚本生成该会话的日志检查点。第 36 次推进后，向上翻六页使早期条目的按钮从画布外移动到可点击区域，点击后恢复该条对白并继续执行。原脚本的返回按钮恢复打开日志前的等待上下文。重播按钮通过 `script/log/main.s` 请求声道 16 播放。CLI 使用独立的静音播放观测器，实测确认同一音频摘要的播放进度和结束回执。 [读档后的翻页、跳转与播放验证](../private/title-05/reports/compat-r15/post-load-backlog-verified.json)

第五作系统数据使用固定 EXE 摘要核对的格式常量。普通和快速保存复用配对发布事务，以剧情槽发布为提交点。独立解析确认两次发布都更新原有标量并新增两条标签记录，随后新进程可从保存的剧情和系统数据继续对白。用真实槽及系统数据在隔离目录构造提交前后两种中断状态与冲突状态，CLI 恢复分别得到旧系统数据、保留已发布的一对文件、拒绝冲突。确认从标题退出时，第五作入口为 `script/title/main.s` 第 96 行，写回后执行既有启动清理；重新启动可以读取发布结果。 [标量和日志对照](../private/title-05/reports/compat-r07/system-semantic-deltas.json) · [原版退出源码范围](../private/title-05/reports/compat-r07/system-quit-source-probe.json) · [退出与恢复对照](../private/title-05/reports/compat-r07/system-quit-and-recovery-verified.json)

镜头正逆矩阵按原版 `0x6a5e4c` 与 `0x6a5fa8` 所用的变换及 `0x4fc638` 所示行向量旋转重建。活动方波、三角波及绝对值变体按原版分支采样，淡入淡出使用原版 `0x5ca31c` 路径推导的包络。正弦变体按静态分支的 1,024 级索引建立候选表，原版表值尚未比对，支持范围为 `inferred`。合成输入验证了旋转矩阵、确定性波形和淡出。现有原版槽仅覆盖已到期的镜头生成器。活动随机模式继续报告 `unsupported`。 [原版静态证据](../private/title-05/reports/compat-r06/v11-waveforms-rea.json) · [合成输入检查](../private/title-05/reports/compat-r06/check-waveforms.log) · [已有原档生成器采样](../private/title-05/reports/compat-r06/existing-camera-generator-samples.json)

第五作原版 `0x6d22d0 → 0x6b148c → 0x6b06f8` 将镜头矩阵传入图层绘制，`0x6b0810` 对优先级做含上下界的比较。CLI 从同一视觉时钟采样保存与绘制。普通栅格和已接入的纹理键应用相同的二维矩阵，模式 2 使用本机插值候选。真实槽 1 的背景边界与 115% 矩阵计算一致，屏幕选择按钮位于镜头范围外。隔离槽重建 150 毫秒的过渡起点后，在本机继续采样到 300、600 毫秒，终点画布与该真实槽的本机参考一致。其他混合与复杂纹理组合仍按诊断边界处理。 [原版绘制静态链](../private/title-05/reports/compat-r08/camera-draw-rea.json) · [本机合成对照](../private/title-05/reports/compat-r08/camera-preview-verified.json)

原版槽 5 的隔离副本进入第二章，从 `k02_01.s` 第 23572 行触发 80 秒的镜头过渡。普通保存菜单在 1,000 和 1,250 毫秒写入当前、起始及目标姿态。独立进程从保存点恢复后，在 1,000、1,250、1,750 毫秒的镜头变换和画布均匹配连续回放，随后两次对白推进也一致。继续推进后再次覆盖存档，独立进程读回到 1,500 毫秒，与连续回放的画布和对白一致。 [运动中保存、重启和覆盖对照](../private/title-05/reports/compat-r12/active-camera-save-verified.json)

恢复第二章场景时，存档内嵌的 JPEG 让两组系统按钮失去透明度。V11 恢复先匹配按钮容器摘要，再用本机已选定的原 PNG 重新编码。只有输出逐字节匹配内嵌 JPEG 时才恢复 PNG。两份实况槽的 20 个按钮纹理均满足该校验。恢复后的 1280×720 本机画布与连续回放逐像素一致。 [纹理与缓存字节对照](../private/title-05/reports/compat-r12/chapter2-moving-slot-50-0-resolved-fields.json)

第五作的 `data7.pack/misc/misc.s` 与已核对的第四作 `data8.pack/misc/misc.s` 摘要一致，复用第 387 行写入和第 388 行返回的约束。启动备份按所选脚本摘要校验第 25 行确认与第 31 行读档，并复用 V11 恢复。真实 CLI 回放覆盖确认、拒绝、损坏备份、退出清理以及按指定自动槽名恢复。配对发布时预留的系统数据摘要同时约束 `sdat,l` 的重载，读档采纳后可校验当前已提交数据。实际观察器只在核验过的对白等待脚本位置推进音频时钟，并等待所选声道报告结束。后续选项回放也验证了剧情触发的自动槽写入。 [确认、对照和回归报告](../private/title-05/reports/compat-r09/fifth-recovery-verified.json) · [原版脚本字节范围](../private/title-05/reports/compat-r09/save-recovery-script-sites.json)

原版第五作 `0x6d5218` 从实例 `+0x154` 写入 419 字节固定块，`0x6d9434` 从实例 `+0x15c/+0x160` 读写普通锁和自定义锁。V11 使用固定块内的 `+8/+12`。早期本机槽按已知零初始化块的旧形态读回，重新写入采用原版版本字和位置。原版槽 9 选择分支后，原脚本在第二个选项前写出 `AutoSaveData1.svd` 并更新系统数据。独立进程从 `misc.s` 第 388 行继续到相同选项，推进两次后的对白和停点与连续回放一致。 [第五作原版锁字段](../private/title-05/reports/compat-r10/v11-system-lock-rea.json) · [选项自动保存和读回](../private/title-05/reports/compat-r10/natural-autosave-verified.json)

第五作 `ad` 和 `div` 调用 `0x4e65b4` 时启用引号跟踪，分隔符只有在引号和括号之外才切分。Swift 依据 V11 槽头配置启用此行为。第七槽进入第十三章下一场景时，原脚本的引号内镜头参数完整进入生成器并捕获对白检查点。推进 24 次后正常等待。 [原版分隔调用](../private/title-05/reports/compat-r10/v11-script-split-rea.json) · [第七槽回放](../private/title-05/reports/compat-r10/slot7-camera-latest.json)

第五作 `misc.s` 第 422 行通过 `mdat` 保存选择内存检查点。V11 持久内存槽复用普通保存的槽封装和线程校验。第十九章的检查点随后随普通槽写入，独立 CLI 进程读回内嵌槽并从第 424 行恢复到选择，重新选择后两次推进与连续回放一致。 [内存槽发布与读回](../private/title-05/reports/compat-r11/generated-selection-verified.json)

本机 12 份原版内嵌选择槽都将活动游标保存为去除制表符后的第 422 行行尾。恢复前校验脚本摘要、行缓冲区摘要和 `mdat` 作用域，随后从第 424 行继续。原版局部标签 `@@!Misc_MemorySave_Point` 用来定位游标，调用帧依据脚本中的 `@@!Misc_MemorySave` 入口和三个已核对的返回位置构造。选择调用需匹配脚本展开后的列位置、`ParamCount` 和每个已保存的 `ParamStr`。第 2 槽的第三个选项已实测续行。检查的 12 份槽内均只包含 `SelectSaveData.svd`。 [原版游标和十二槽对照](../private/title-05/reports/compat-r11/original-selection-verified.json) · [内嵌槽记录](../private/title-05/reports/compat-r11/all-original-memory-streams.log)

第五作设置脚本沿用核验过的滑钮和两种滑轨摘要，可复用现有指针坐标映射。背景音乐、主音量和语音音量经脚本回调进入 `SystemData.dat`。透明度和文字速度是引擎配置字段，CLI 通过第四作已有的 `Configuration.json` 接口原子写入隔离目录。文件绑定原始配置摘要。独立进程读回后，五项的原脚本滑条位置均匹配已保存值。 [设置保存与读回](../private/title-05/reports/compat-r21/config-bgm-verified.json)

第五作的 KR 结尾在 `root.s` 第 1,639 至 1,640 行设置通关和鉴赏标志，标题第 229 行据此判断鉴赏按钮是否锁定。空目录完整回放在正常退出时发布系统数据。独立解析确认新文件有 361 个文件日志项及 139 个标签日志项。重启后，CG 和回想依各自脚本的 `flog`、`llog` 查询显示本路线已开启的条目。两个菜单各抽查一个仍锁定的条目，点击均未消费。此结果覆盖主动启用候选历史记录的本机 CLI 路径。 [脚本字节范围](../private/title-05/reports/compat-r22/unlock-and-return-source-evidence.json) · [首次通关与鉴赏对照](../private/title-05/reports/compat-r22/fresh-kr-gallery-verified.json)

游戏内返回标题经过独立的系统确认任务。第五作 `data7.pack/script/sequence/onreset.s` 与第四作 data8 的同名文件逐字节一致。共享运行时在链接任务中按路径和完整摘要识别两份脚本的第 23 行，确认时恢复标题，取消时恢复暂停的对白。两作均通过原按钮、原确认框和后续对白回放。 [脚本字节对照](../private/title-05/reports/compat-r23/window-reset-source-evidence.json) · [确认与取消实测](../private/title-05/reports/compat-r23/window-reset-verified.json)

从第五作原版槽 7 走到 R 结局后正常退出，实际触发成对的 `SystemData.dat` 写回。独立进程重新验证系统头、63 个标量数组，以及 1,315 个文件日志键和 450 个标签日志键；R 通关标志仍为 1，其他已有值与日志摘要保持一致。槽 7 的摘要不变。此输入原先已有 R 通关标志，因此回放验证了退出写回保留结局状态，不测量首次解锁转换。 [R 结局后的系统数据写回](../private/title-05/reports/compat-r23/slot7-r-persisted-system-verified.json)

第五作原版槽 1 也从标题恢复，经 M 路线结局及正常退出完成系统写回。独立进程读回后，校验通过的 1,315 个文件日志摘要相同，标签日志由 450 项变为 451 项；五份原版普通槽均保持逐字节不变。输入系统数据已有 M 通关标志，因此本次验证覆盖结局之后的日志和系统数据写入。静音观察器在路线后段记录 230 次播放启动及 6 次播放完成。 [M 结局后的系统数据写回](../private/title-05/reports/compat-r24/slot1-m-persisted-system-verified.json)

第五作原版槽 9 从标题读回到 K 路线后段，选择两项并走至 `k22_01.s` 结束，正常退出写入配对系统数据。独立检查确认文件日志摘要相同、标签日志增加三项，原版普通槽的字节保持不变。 [K 结局后的系统数据写回](../private/title-05/reports/compat-r24/slot9-k-persisted-system-verified.json)

## V11 槽后窗口 Skip 的 CLI 音频与 timer 候选（2026-12-11）

- `main.swift` 的 `waitingForFrame` 分支在 `continue` 前先调用 `retainActiveChannels`，清除机器状态已停止的播放器。帧后如声道消失，只有当新 completion event 的 channel、source 和 playbackStartStep 精确对应帧前快照时才接受；剩余声道仍检查身份与类别增益。这修复了保存恢复后 observer 残留声道在后续自然结束时产生的 `machine_stream_missing`。原版时序等价仍为 `not_tested`。[修复前](../private/title-05/reports/compat-r26/kr-r217-saved-voice-skip-draw-loop.json) · [帧/EOF 回归](../private/title-05/reports/compat-r26/r218-audio-eof-continue-6m-4096frames.json)
- `ScriptMachine.researchHasOnlyDispatchableActiveTimers` 只认 interval 有效、未到期且 callback 参数为空的活动 timer。`main.swift` 仅在 Skip followthrough、无 pending skip time 时允许该 timer 候选；活动流音频还要通过 observer identity/位置检查，并受 `research-timed-realtime-max-frames` 显式上限控制。该模型依据本机 CLI 路径，原版 callback/音频时序仍为 `not_tested`。[timer 路径](../private/title-05/reports/compat-r26/r222-skip-timer-realtime-38m.json)
- 采样预算默认 64，显式可提高至 8192；这只是有界研究上限。并行回放出现过 `research_skip_draw_audio_identity_unsupported`，单进程 12M 路径未复现，故尚未判明并行 wall-clock 影响或 DirectSound 声道是否相关。DirectSound 观察候选会静音播放，original output 仍为 `not_tested`。
- V11 槽 13 的 Skip 回放以候选时钟到达 `title/main.s:39` 的分支状态为 `inferred`；带资源 provider 的 `[1,1,2]` 路径也继续到后续选择等待。late provider 仅按固定 receipt 摘要将单项私有资源副本写入受限缓存；原版包保持只读，未上传。私有进度与逐次报告见[第五作进度](../private/series-04-05/fifth-native-progress.md)。
- choice `[1,1,2,1,1,0,1]` 的长程报告在 `avgsystem_movie.s:154` 遇到 active movie，`consumeResearchWaitZeroClock()` 仍会因有剩余电影时钟而拒绝。当前没有把 movie 解码时长直接替换成原版 Skip 时钟；Theora 分支需要单独核对 request source、duration 和 callback 顺序，状态仍为 `unsupported`/`not_tested`。[受限 movie wait 证据](../private/title-05/reports/compat-r26/r243-saved-skip-choice1121001-strict-title-96m.json)

从第五作标题新开后，研究 CLI 触发原标题 Auto 按钮回调，播放模式由 0 变为 2。静音 AVAudioPlayer 上记录三帧实时时钟，首句原始语音收到结束事件。Release CLI 后续处理实测到 `timedStopRequest=1,500 ms`，以七个实时时钟采样推进，完成六次 stop 回调、一次媒体交接和一次声道切换；随后脚本进入日志跳转临时主存档请求。该续行是 `inferred`，最终输入等待及原版时序仍为 `not_tested`。[首句自动播放](../private/title-05/reports/compat-r26/new-game-auto-verified.json) · [timed-stop 候选](../private/title-05/reports/compat-r26/new-game-auto-timed-stop-release-r3.json)

空存档 Release 复跑将 Auto 候选延长到 16 条后续行，记录八次 channel 16 语音完成和两个 1,000 ms stop 回调，最终在第 406 行等待输入。随后 8 次 source-limited `sysbutton[1]` 候选输入均被宿主消费，但机器仍停在同一事件等待、前后可见文字摘要一致；事件行号未逐项记录，具体按钮效果未判定。[多行 Auto 续行候选](../private/title-05/reports/compat-r26/new-game-auto-empty-bank-after-timed-stop-release-r8.json) · [事件输入复跑](../private/title-05/reports/compat-r26/new-game-auto-empty-bank-button-followthrough-r10.json)

第四作与第五作的静态声音分派都将声音作用域的 `t` 参数写到声道记录 `+0x11 + index*0x83`；两版 setter 函数体 28 字节相同。第五作 `?vtn` 查询读取同一字段。本地解释器将 `t` 和流声道 `?vtn` 映射到 `SoundChannel.volumeType`，并保留独立 TimerObject 分支。Release r20 实际执行 `t/v/p` 后回到第 406 行等待；r21 对第 409 行回调重复 8 次仍停在同一等待点。原版播放时序和对白继续仍为 `not_tested`。[跨版本静态与回放证据](../private/title-05/reports/compat-r27/sound-t-dispatch-evidence.json)
开场窗口 Skip 的 Release CLI 已实际派发跳过。启动 Theora 时钟 13,466 毫秒来自固定影片的帧率和总帧计数，状态为 `inferred`。原版第五作的 11 版图像记录从对象 `+0x330` 写出 2,654 字节。动作成员、舍入后的动作时钟、浮点动画速度分别位于记录 `+0x808`、`+0x898` 和 `+0xA46`，写入时清零记录 `+0x814`。共享核心在第五作 V11 存档中对有独立动作时钟的 ABMP 图像采用此布局。r211 的开场复跑通过了此前阻塞的 `cursorimage` 临时存档请求。第 9 槽前后两次载入均推进一项选择和两次对白点击，停点和两层可见对白摘要一致。原版动态时钟及整作兼容仍为 `not_tested`。 [静态字段核对](../private/title-05/reports/compat-r26/image-record-v11-clock-static-r211.json) · [第 9 槽对照](../private/title-05/reports/compat-r26/slot9-v11-motion-r211-comparison.json)

第四作和第五作的流音量分支都按 1/256 换算脚本目标。静音 CLI 观察器按播放器的包络范围跟踪该值，并独立检查声道类别增益和播放实例。第五作开场复跑确认目标 384 的交接。r212 将有限的对白点击回调纳入同一观察段，使用单调时钟采样后派发原脚本回调。选择菜单的 `clk` 按计时器与点击等待中先到的截止点推进，选后不足一帧的等待按余量推进。r213 复用应用的停止快进状态切换，回到普通对白循环后由原脚本打开日志并确认跳转。第 134 号检查点的落点及两次续玩匹配独立对照。实听输出、Windows 原版动态时序为 `not_tested`。[两作静态证据](../private/title-05/reports/compat-r26/stream-volume-static-r211.json) · [定时回调](../private/title-05/reports/compat-r26/opening-window-skip-r212-timed-stop-check.json) · [停止快进与日志跳转](../private/title-05/reports/compat-r26/opening-window-skip-r213-log-jump-verification.json)

第五作独立 Theora 的 `ps` 写入波形输入倍率，对应管理器 `+0x464` 和 V11 记录 `+0x8ac`。动作与图层按另一项动画速度推进，由管理器 `+0x440` 参与计算。第四作对应 setter 直接写 `+0x440`。第二章雾效的原脚本设 `ps,50`，普通存档保留该值及独立图层时钟。针对已核验的第五作角色图层，只有资源重新编码后与槽内 JPEG 字节一致才取回原 PNG。Mac 上存档读回的相机、雾效帧、两次画布采样及两次续行分别匹配连续回放。连续 Skip 在同章越过原停点，随后达到静音音频观察器的时间上限。Windows 动态时序为 `not_tested`。 [静态字段核对](../private/title-05/reports/compat-r26/standalone-video-rate-r214-static.json) · [雾效存读档](../private/title-05/reports/compat-r12/slot13-fog-r214-save-reload-comparison.json) · [连续快进](../private/title-05/reports/compat-r26/opening-window-skip-r214-fog-pass-verification.json)

V11 图像在加载和读档时可从交织的 Theora 与 Vorbis 页直接核对循环时长。开场资源的视频轨有 404 帧，按每秒 30 帧截断为 13,466 毫秒。副轨只通过独立序号、包边界及结束标记核验，视频时钟使用 Theora 的帧包及粒度位置。独立探针实测旧单轨入口仍拒绝该双轨文件。CLI 在无手工时长输入时从标题捕获 40 个临时检查点，日志跳转落点、一次续行与两次续行分别匹配独立对照。帧解码探针还抽查了视频的第 0、300 和 403 帧。 [开场 Ogg 页与字节范围](../private/title-05/reports/compat-r26/opening-multiplexed-video-r215-evidence.json) · [日志跳转复验](../private/title-05/reports/compat-r26/opening-window-skip-r215-native-clock-verification.json)

普通槽与临时检查点共用 CalVal 构建。音频及显示段改写前先验证活动例程局部变量和全局对象，改写后重新定位 CalVal。模板内容逐字节相同时复用已编码的全局区。最终重建仍校验线程、CalVal、索引局部变量及引擎尾部边界。第五作开场复跑到第 240 个临时检查点，日志位置、可见文字和画布匹配旧版。隔离普通槽经独立进程读回并继续两次对白。 [日志回放](../private/title-05/reports/compat-r26/checkpoint-assembly-r216-regression.json) · [普通槽](../private/title-05/reports/compat-r12/slot13-fog-r216-save-reload-comparison.json)

CLI 可在确认读入普通 V11 槽后调用原脚本的窗口 Skip。槽读取器核对引擎状态后已将模式与快进标志复位，Skip 直接使用该值处理首次绘制前的 `?skp`，随后由帧更新取样。第二章雾效槽读回后实际推进了 189 帧并写入 95 个临时检查点。另一处普通槽也成功派发 Skip，读到下一处对白等待。此前从标题新开并停止快进后的日志跳转回归仍与独立连续回放吻合。 [两个普通槽](../private/title-05/reports/compat-r26/kr-r217-window-skip-from-save-verified.json) · [标题与日志回归](../private/title-05/reports/compat-r26/kr-r217-cold-regressions.json)

[OpenSpec 技术设计](../openspec/changes/support-series-library/design.md) · [实施任务](../openspec/changes/support-series-library/tasks.md)

## 第五作 V11 槽后 Skip 的 Theora 无界面候选

`--research-movie-decode-to-end-candidate` 只在窗口 Skip、Skip frame/time 与本地解码器同时启用时可用，单次回放最多处理 8 部影片。`--research-draw-frames` 的显式上限现为 32,768，默认值不变。`HeadlessMovieHost.decode` 校验影片来源摘要，再用 FFprobe 读取时长并让 FFmpeg 解码全片；`ScriptMachine.acknowledgeResearchMovieDecodedToEnd` 核对请求与资源摘要后把逻辑影片剩余时间置零。回放器只在影片停止 callback 已到期且没有活动 timer 时派发该 callback。[解码器](../native/Sources/MangekyouScript/HeadlessMovieHost.swift#L32) · [状态候选](../native/Sources/MangekyouCore/ScriptMachine+AudioHost.swift#L256) · [帧预算](../native/Sources/MangekyouScript/ScriptValueOptions.swift#L114) · [CLI 门槛与报告](../native/Sources/MangekyouScript/ScriptOptionValidation.swift#L227)

该路径不渲染影片帧，也不证明原版播放调度、视听同步或 Skip 与 Theora 的时钟关系。r252 从固定 V11 SaveData13 副本按 `[1,1,2,1,1,0,1]` 输入，解码启动 OGV 与结局 OGV，最后一部时长为 91,110 ms，派发 1 次影片停止 callback；随后在 `avgsystem_select.s:101` 等待第八项选择。r253 与 r257 显示第八项索引 0、1 后都需要第九项；r255 在第二段 Skip draw 用满 16,384 帧。将显式预算提高到 32,768 后，末两项后缀 `00`、`10`、`01`、`11` 的 r256、r258、r259、r260 均消费 9 项并以 `routeTitleReady=true` 返回 `title/main.s:39`（分别 79,160,732、79,160,826、79,111,459、79,111,862 步，均 `issue=null`）。四条路线仍为 `inferred`；影片呈现、原版时序、原版结局及整作兼容仍为 `not_tested`。[r252 影片等待](../private/title-05/reports/compat-r26/r252-route-skip-choice1121001-movie-decode-end.json) · [r256](../private/title-05/reports/compat-r26/r256-route-skip-choice112100100-movie-decode-end.json) · [r258](../private/title-05/reports/compat-r26/r258-route-skip-choice112100110-movie-decode-end.json) · [r259](../private/title-05/reports/compat-r26/r259-route-skip-choice112100101-movie-decode-end.json) · [r260](../private/title-05/reports/compat-r26/r260-route-skip-choice112100111-movie-decode-end.json)

## 第五作空存档 Auto timed-stop 续行候选（2026-12-11）

`sampleAutoPlayback` 在上一条 Auto 行已观测到播放、且显式请求的 timed-wait 额度仍有余额时，会先推进已挂起的正时长等待，再采下一条 Auto 行；等待次数仍受 `--research-auto-timed-waits` 限制。[CLI 候选实现](../native/Sources/MangekyouScript/ReplaySession+AutoPlayback.swift#L459)

r279 使用空存档、1,024 次开场点击、16M 步上限和固定 r211 image recipe；报告字段显示一条 300 ms timed-stop 完成、消耗 3 个 elapsed ticks 并消费 fresh zero-clock，之后记录 8 条额外行、2 条 timed-stop 后行和 10 次 headless text-wait completion。机器以 `issue=null`、`phase=waitingForEvent` 停在 `data7.pack/avg/imoscripter_custom.s:503`，共 5,340,455 步；`originalFilesWritten=false`、`externalUploads=false`。r278 将 timed-wait 额度设为 2 时，仅第一条等待到达；第二条报告 `finite_click_timed_wait_not_reached`，未观察到第二个 authored timed-stop。r281/r282 的 `sysbutton:1` 事件虽绑定到 source 与 callback line 502/510，实际消费数均为 0，host readiness 为 false；不能据此把 r281 的 line 511 位置变化归因于按钮。r284/r285 去掉预设行号但保留 source 限制后，按钮分别消费 1 次和 8 次，命中行均为 `imoscripter_custom.s:567`；两份报告的最终位置仍为 line 503，message surface 摘要 SHA 与 r279 相同。候选状态为 `inferred`，原版文字动画、事件时序、Auto 音频调度、按钮原版语义、后续分支和整作兼容仍为 `not_tested`。[r278 双等待额度报告](../private/title-05/reports/compat-r26/r278-new-game-auto-empty-bank-two-timed-waits-eight-plus-two-lines.json) · [r279 完整回放报告](../private/title-05/reports/compat-r26/r279-new-game-auto-empty-bank-after-one-wait-eight-plus-two-lines-follow-waits.json) · [r281](../private/title-05/reports/compat-r26/r281-new-game-auto-sysbutton1-at-line502-after-one-wait.json) · [r282](../private/title-05/reports/compat-r26/r282-new-game-auto-sysbutton1-at-line510-after-one-wait.json) · [r284](../private/title-05/reports/compat-r26/r284-new-game-auto-source-limited-sysbutton1-observed-callback.json) · [r285](../private/title-05/reports/compat-r26/r285-new-game-auto-eight-sysbutton1-source-only-callback-receipts.json)

## 第五作 PACK 槽位与编号静态对照（2026-12-11）

固定 EXE SHA-256 `769b434e98c99ae559a143014fdfad84a1a0a51c9f6e9c54e6945beaace4fa10` 的 Ghidra 记录 `FUN_004f0c94` 从槽位 31 向 0 查询，命中后跳出；Rizin 直接反汇编 `fcn.0070e914` 显示它对活动槽位索引使用 `data%d.pack` 格式串，索引范围为 0–31。该格式串的原始引用为 `美少女万華鏡.exe`、offset `0x30ddc0`、length 24 字节（UTF-16LE）。这为最高包号候选策略提供了静态索引依据，但日志中的文件名仍不能单独证明实际归档打开及冲突资源运行时等价；因此最高包号清单和基于它的路线回放继续标为 `inferred`。[槽位与编号证据](../private/title-05/reports/compat-r30/pack-slot-index-static.json)

## 第五作场景回退模块目录核查（2026-12-11）

固定 qlie-unpack commit `531694715df21a9940578f4319d246ac8aa794de` 对原版 `GameData/data0.pack` 至 `data9.pack` 只读建立目录索引，共 13,477 条成员记录；按大小写折叠路径查找 `Main_SceneTop`、`Main_SelectLoad`、`SceneTop`、`SelectLoad` 均无匹配。检查 `GameData/System` 只发现 `config.txt`。此范围只验证目录元数据，payload decode 与场景回退实际执行均为 `not_tested`，没有改写或解压原包。[r30 场景源审计](../private/title-05/reports/compat-r30/scene-start-source-audit-r30.json) · [全部 PACK 目录摘要](../private/title-05/reports/compat-r30/scene-start-directory-index/summary.json)

r31 将本机私有脚本副本扫描范围扩展到 329 份；词法器无失败，目录相对路径及摘要与 r09 长路线副本完全一致。`^rewindpoint`、`^savescene`、`^savetext` 共得到 7 个去重后的源码字节范围，均在两个 `avgsystem_*` 帮助脚本内，且按命令字段呈现在注册/移除候选参数中；场景子目录无字面命中。固定 EXE SHA-256 `769b434e98c99ae559a143014fdfad84a1a0a51c9f6e9c54e6945beaace4fa10` 经 Rizin 0.9.1 静态字符串查询也没有这两个模块/标记名。此处不等同于原版执行：索引未解码 PACK 载荷，字面命中不证明参数或回调语义，场景回退仍为 `not_tested`。[r31 限域扫描](../private/title-05/reports/compat-r31/scene-start-rewind-literal-scan.json)

r330 将第五作实际启动脚本 `data0.pack/startup.s` 交给本机 CLI，在只读 `GameData/System/config.txt`、固定的私有资源副本、已存在的选择清单及有界静音媒体解码下到达 `data9.pack/scenario/name/name.s:160`，共 77,327 steps。trace 记录 `avgsystem_custom.s` 上 20 个替换注册候选，其中 `^rewindpoint` 在 line 71 注册；`header.s:12` 的 `logjumppoint` 和 `header.s:13` 的 `checkpoint` 各派发两次。没有 `^rewindpoint` 派发，所以通用替换执行路径为 `inferred`，场景回退本身仍为 `not_tested`；资源选择清单也仍是 `inferred`。[r330 回放](../private/title-05/reports/compat-r31/r330-startup-title-long-clock.json) · [回退钩子审计](../private/title-05/reports/compat-r31/scene-rewind-runtime-audit.json)

## 第五作 V11 SaveData1 标题读档续玩对照（2026-12-11）

r302 到 r306 分别请求 1、5、20、64、320 次消息点击，均从真实 SaveData1 副本恢复到 `avgsystem_select.s:101`，消费选择索引 0 后沿同一 Auto/消息路径推进；这些停点仍在 `imoscripter_custom.s:511`，报告 `issue=null`。r307 请求 1,024 次点击，实际消费 534 次后经过 `mroute/moyokaend.s:3096` 并返回 `title/main.s:39`，共 3,096,558 步；其存档 SHA、选项、最终步数和终点与独立已 verified 的 M 路线记录一致。恢复报告中 20 个内置身份 verified、7 个仍 inferred，JPEG 滤镜候选校验通过，且没有写回原存档。该槽的 `ppngpool` 通用身份检查虽报告 unsupported，但 SaveData1 pool cardinality 报告显示单实例、base field 为 0、名称数为 0；`stageSavedEmptyImagePool` 在恢复时确认该空池并跳过预加载，r307 记录 `stagedEmptyImagePool=true`。另对固定解析器验证的全部 329 个 `.s` 副本运行 `qlie_lex`，command/setting/macro/include/label/lineTag/sound identifier 字段均未直接引用 `csr/scsr/cam/clip/reg/twitter/ext`；Ghidra VMT dispatch 与 Rizin VMT 前缀扫描显示七类共用 `objd` read/write callbacks `0x6b20a8`/`0x6b2118`，但未验证其脚本方法或间接/原生访问。非空 pool、opaque 方法和 PC 行为仍为 `not_tested`。此结果增强了 SaveData1 本机读档续玩的证据，但报告和源选择清单仍为 `inferred`，完整作品兼容仍为 `not_tested`。[r307 完整回放](../private/title-05/reports/compat-r26/r307-v11-save1-choice0-1024-message-clicks-after-recovery.json) · [空 pool 专项审计](../private/title-05/reports/compat-r30/ppngpool-empty-stage-r307.json) · [opaque VMT 静态摘要](../private/title-05/reports/compat-r30/v11-opaque-builtin-vmt-summary.json) · [329 个脚本词法扫描](../private/title-05/reports/compat-r30/v11-opaque-builtin-script-refs-all-scripts-lexical.json) · [M 路线基线](../private/title-05/reports/compat-r13/original-slot1-m-title-verified.json)


## 第五作 Auto 的 vtn 脚本覆盖（2026-12-11）

对 329 个上游解码并逐文件 SHA 校验的 `.s` 源，以 `qlie_lex` 的 native-grouping 词法记录扫描到 278 个 `vtn` 字段，但没有字面 `?vtn` 查询。r307 的真实 SaveData1 路径执行了 1 次 sound `vtn` 和 5 次 button volume-type setter 候选；trace 状态为 inferred，未导出返回值，也未观察可听效果。固定 EXE 的 setter 静态证据可支撑字段映射，原版动态播放、`?vtn` 使用范围、PC 时序和整作 Auto 仍为 `not_tested`。[词法扫描报告](../private/title-05/reports/compat-r30/vtn-lexical-call-scan.json) · [r307 trace](../private/title-05/reports/compat-r26/r307-v11-save1-choice0-1024-message-clicks-after-recovery.json)

## 第五作 KR Auto 静音实时观察路径（2026-12-11）

r339 实时 Auto 回放在 1,600 次启动上限处停止；回查 `playerVolumes` 发现旧 helper 的 `silent-observed-voice-waits` 分支没有传 `researchMutedVolumeOutput`，音量样本非零，因此那次不能称为静音观察。修复后，CLI 允许在 `completeObservedVoiceWaits && observeLiveAudio` 下显式启用 `--research-muted-volume-output` 而不启用音量滤镜；私有回放 helper 增加 1–8,192 次 observer-start 限额，并允许至 900 秒的有界观察。Swift Release CLI 构建完成，Python 374 项中 371 通过、3 跳过，上游 8 项 verified。r341 复跑使用静音音量输出、2,856 次启动及 61 次播放完成，零控制拒绝，播放器音量样本均为 0；KR 两个选择索引 0 后以 `routeTitleReady=true` 回到 `title/main.s:39`。结果仍标 `inferred`：`researchAutoFrameElapsedTicks=[]`，没有验证自动 timer 自主推进或原版时序，整作兼容继续 `not_tested`。[r341 报告](../private/title-05/reports/compat-r26/r341-auto-kr-real-time-muted-8192-900s.json) · [运行时汇总](../private/title-05/reports/compat-r26/r341-auto-kr-real-time-muted-8192-900s-summary.json) · [限时的 r339 对照](../private/title-05/reports/compat-r26/r339-auto-kr-real-time-silent-observer.json)



r343 首次 AutoWait 的 3 帧实时采样观察到 play；语音 EOF 随后触发 1,500 ms authored timed-stop。r345 修正 CLI 的 timed-wait followthrough：允许首次 Auto 帧产生的 play 在第一条额外线之前关联到 timed-stop，完成 7 个实时 tick 采样、6 次 stop callback、一次媒体交接及一次声道切换；随后一条额外语音在 channel 16 完成。后续又在 `imoscripter_custom.s:453` 遇到另一处 timed-stop 等待（`timed_stop_wait_requires_explicit_followthrough`），所以 Auto 仍未完整续行。该结果是本机候选主机调度路径，不是原版时序等价证据；Auto 保持 `inferred`、full-game compatibility 为 `not_tested`。[r343 首个 AutoWait](../private/title-05/reports/compat-r26/r343-auto-kr-one-observed-auto-line.json) · [r345 timed-stop 跟进](../private/title-05/reports/compat-r26/r345-auto-kr-first-timed-wait-after-eof.json)

r347 在相同实时静音模式下继续 8 条初始 Auto 行及 8 条 timed-stop 后续行。trace 记录 AutoWait 9 帧、Auto 模式 0→2、两个 1,000 ms timed-stop 均完成并消费 zero-clock；14 次播放器启动中 9 次完成，零控制拒绝，所有播放器音量样本为 0。它停在 `imoscripter_custom.s:503` 等下一次事件，没有剧情选择或标题返回，因此只能证明本机有界候选计时/音频链可继续推进有限批次，不证明 PC timer/EOF 时序，也不改变整作 `not_tested`。[r347 实时静音 Auto 批次](../private/title-05/reports/compat-r26/r347-auto-kr-after-timed-lines-one-message-click.json)。

r352 为研究 CLI 增加了“显式选择 + Auto 跟进”组合入口，并以严格 KR 回标题门槛运行 `[0,0]`；源脚本主机返回标题成功，但 主回放消费姓名输入和消息点击并到达标题；其 AutoAdditionalLines 探针在 `data7.pack/script/title/main.s:130` 报 `auto_wait_not_reached` / `text_wait_or_unconsumed_input_outside_profile`，未处于 AutoWait。r352 证明显式选择组合可回标题，不验证剧情中的自动续行。[r352 回放](../private/title-05/reports/compat-r26/r352-auto-kr-explicit-choice-followthrough.json)

r355 把显式 KR 选择序列并入 Auto timed-followthrough 研究入口。Auto 按钮实际派发并保持模式 2，脚本在 `imoscripter_custom.s:375` 等待；after-line wait 计数 9 次完成后，下一次 timer 检查以 `timed_stop_frame_clock_reset_pending` 停止，因为该续行前没有找到满足“源位置之后且绘制之前”的新 zero-clock 记录。选择队列因此仍未消费；不放宽这个零时钟校验，Auto 路线仍为 `inferred`，原版 timer 和 PC 对照为 `not_tested`。[r355 回放](../private/title-05/reports/compat-r26/r355-auto-kr-explicit-timedfollowthrough-anchor.json)
## 第五作 V11 活动 camera motion 保存与独立读回（2026-12-11）

r313 在空档案 KR 真实脚本路径执行 `--research-window-save-during-camera-motion`；收据显示保存时 camera motion elapsed 为 1,000 ms、duration 为 80,000 ms，起点和目标不同。保存输出为私有 `SaveData0.svd`（929,370 字节，SHA-256 `67ea98459c763bf0511084037f80f6285f7e599e53536878eff4d9240a43a69a`）。r314 在独立进程读回，V11 header 与 engineState 均为 `verified`，cameraMotion 的 elapsed/current/start/target 保留；4 条流恢复并调度，`audioGaps=[]`。本地活动平移/缩放生成器 roundtrip 为 verified；rotation=[0,0,0]，故非零 Z rotation、原版字节等价、PC 对照与整作兼容仍为 `not_tested`。[r313/r314 完整审计](../private/title-05/reports/compat-r31/v11-active-camera-save-roundtrip.json) · [r313 写入报告](../private/title-05/reports/compat-r26/r313-empty-bank-kr-silent-live-observer-camera-save.json) · [r314 独立读回](../private/title-05/reports/compat-r26/r314-readback-r313-active-camera-save.json)
