# Mac 功能里程碑与验收

当前交付目标是在 Apple Silicon Mac 上使用本机原版资源游玩第四作。构建和启动见 [README](../README.md)，阶段性研究见[文档索引](README.md)。

| 功能 | 状态及验收范围 |
|---|---|
| 主线运行 | `verified` · 实际窗口从标题进入剧情并在结局后返回。六项分支从隔离 Mac 自动档续跑，在第 59049000 步返回标题。5855 个内存检查点全部捕获，零写档拒绝、缺层或未支持动画，输入槽摘要一致。 |
| 鉴赏与回想 | `verified` · Mac 窗口实测 CG 两页、17 项回想自然返回、27 首音乐播放请求；用户确认音乐有声。 |
| Mac 存档与读档 | `verified` · 普通槽、快速槽、选择前自动档、读回续玩、覆盖、删除及取消均有本机回执。签名包读回普通自动档后完成一次选择及六次对白。 |
| 旧档兼容 | `verified` · 签名包读回已核对的雪景自动档，消费最后选择索引 1，播放 91075 毫秒片尾，在第 7450050 步返回标题，输入槽摘要一致。 |
| 异常恢复 | `verified` · Mac 专用扩展可将安全检查点写入 `ExceptionBackup.svd`，重启后可确认恢复。 |
| 构建与启动 | `verified` · ARM64 包通过本机签名检查。公开启动入口从空缓存读取本机资源，进入可操作标题。 |

## 复核入口

- 最近交付回归为 Swift Release 296 项通过、Python 361 项通过及 10 项跳过、上游 8 项通过。
- 关键回归包括 `testIndependentImageLayerClockRemainderRoundTrips` 和 `testSavedPlaybackConsumesSeekOnce`。
- 本机回执为 `portrait17-story-na4yQtli/route-outcome.json`、`packaged-native-release-896cz1jv/packaged-load-verification.json` 和 `packaged-ending-5wApQL9x/repaired-package-outcome.json`，存于 `private/import-save-cohort-dy5zbuf3/`。完整逐轮记录保存在本机 `private/research-document-archive/`。

原版引擎逐帧等价、部分标题动画和画布外演出细节为 `not_tested`。Windows 原版剧情槽导入不在 Mac 验收范围。
