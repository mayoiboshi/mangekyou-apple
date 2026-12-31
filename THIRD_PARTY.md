# 第三方声明

本项目的 [MIT 许可证](LICENSE)适用于本仓库的自有源码和测试。

- Apple 系统框架由 macOS 提供，适用 Apple 的相关条款。
- FFmpeg 由使用者自行安装，适用其发行版本的许可证。本仓库不附带 FFmpeg。
- QLIE `FilePackVer1.0` / `FilePackVer2.0` / `FilePackVer3.0` / `FilePackVer3.1` 只读归档、PE `TFORM1` 密钥读取与按需 ABMP 容器解析实现（`native/Sources/MangekyouCore/QliePackArchive.swift`、`QlieExecutableKey.swift`、`native/Sources/MangekyouMedia/AbmpContainerParser.swift`）参考 [morkt/GARbro](https://github.com/morkt/GARbro) 的 `ArcFormats/Qlie`（Copyright (c) 2014-2020 morkt，MIT 许可证，含基于 Matsumoto & Nishimura 1997 的 QLIE Mersenne Twister 变体）。
- 原版游戏及其资源归相应权利人所有。本项目不分发游戏文件、存档或回放配置。
