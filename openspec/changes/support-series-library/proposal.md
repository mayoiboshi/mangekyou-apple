# 全系列游戏库

## Why

现有 Apple 原生播放器以第四作为实现基线。系列支持需要识别作品、发行版和汉化组合，并逐作验证路线、存档、画面和音视频体验。

## What Changes

- 支持导入单作目录或扫描系列父目录，建立可重新关联的本机游戏库。
- 支持显式选择与发行版匹配的汉化，隔离各安装组合的资源和存档。
- 先用第四作和另一个样本验证 macOS 命令行流程，再逐作扩展并接入 iPad。
- 建立逐作兼容矩阵，记录 Apple 实测和用户提供的 PC 原版对照证据。

## Capabilities

### New Capabilities

- `series-compatibility`：按安装组合和平台验收路线、游戏系统及 PC 体验。

### Modified Capabilities

- `game-import`：多作识别、汉化选择、重复导入、资源准备和 iPad 导出。
- `script-runtime`：按识别结果启动适配器，保持第四作启动兼容。
- `media-playback`：按安装组合解析实际使用的图像与音视频。
- `save-load`：隔离各安装组合的存档并安全关联第四作旧档。

## Impact

影响导入 CLI、资源准备与导出、运行会话、媒体解析和存档目录。第四作现有启动方式继续可用。首批聚焦命令行，iPad 在 macOS 首批验收后接入。
