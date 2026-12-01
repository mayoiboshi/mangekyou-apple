# 项目文档与研究索引

| 主题 | 入口 |
|---|---|
| 构建、资源前提、启动和存档 | [项目 README](../README.md) |
| 当前 Mac 验收结果 | [功能里程碑](40-feature-milestones.md) |
| 产品与架构 | [产品愿景](42-series-product-vision.md)、[支持矩阵](43-series-support-matrix.md)、[代码架构](41-code-architecture.md)、[目标技术架构](44-series-technical-architecture.md) |
| 第三作与第五作并行开发 | [代码复用评估与 worktree 操作手册](45-parallel-worktrees.md) |
| 研究约束、证据状态 | [项目范围](00-project-scope.md) |
| 归档和脚本研究 | [归档分析](02-filepack-analysis.md)、[脚本分析](04-script-analysis.md) |
| 原生实现与模块选择 | [原生核心](32-native-script-core.md)、[模块绑定](33-module-binding-and-variant-selection.md) |
| 依赖与许可证 | [第三方说明](../THIRD_PARTY.md)、[上游锁文件](upstream-lock.json) |

编号 00–39 的文档保留各阶段研究结论。按各文档中的证据范围理解历史结果。P0 报告是固定脱敏基线，P1 报告只包含脱敏元数据。本机完整日志、回放清单和受限副本保存在 Git 忽略的 private 目录中。

## 本机研究依赖

在了解[第三方边界](../THIRD_PARTY.md)后，可本地准备固定版本的研究工具：

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-research.txt
.venv/bin/python tools/fetch_sources.py
.venv/bin/python tools/verify_upstream.py
```

研究工具链独立于交付的 App。请先检查本机研究资料的内容及分发权限，再决定是否同步或分享。
