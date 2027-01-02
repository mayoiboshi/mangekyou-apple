# 第三方声明

本项目的 [MIT 许可证](LICENSE)适用于本仓库的自有源码和测试。

- Apple 系统框架由 macOS 或 iPadOS 提供，适用 Apple 的相关条款。
- Mac 播放器所需的 FFmpeg 由使用者自行安装，适用其发行版本的许可证。本仓库不附带 FFmpeg。
- iPad 播放器编译时使用 [Xiph.Org 官方发行版](https://xiph.org/downloads/) libogg 1.3.6、libvorbis 1.3.7、libtheora 1.2.0。版本、下载地址和 SHA-256 校验见 [build-xiph.sh](native/iPad/Codecs/build-xiph.sh)。构建过程保留各自的 BSD 许可全文和版权声明，合并为应用内的 `Xiph-Licenses.txt`。仓库未附带第三方源码或二进制库。
- QLIE `FilePackVer1.0` / `FilePackVer2.0` / `FilePackVer3.0` / `FilePackVer3.1` 只读归档、PE `TFORM1` 密钥读取与按需 ABMP 容器解析实现（`native/Sources/MangekyouCore/QliePackArchive.swift`、`QlieExecutableKey.swift`、`native/Sources/MangekyouMedia/AbmpContainerParser.swift`）参考 [morkt/GARbro](https://github.com/morkt/GARbro) 的 `ArcFormats/Qlie`（Copyright (c) 2014-2020 morkt，MIT 许可证，含基于 Matsumoto & Nishimura 1997 的 QLIE Mersenne Twister 变体）。
- 原版游戏及其资源归相应权利人所有。本项目不分发游戏文件、存档或回放配置。
