---
name: keil-flash
description: 在 Windows 上用 Keil MDK µVision 编译、烧写 .uvprojx 工程。适用于指定 Keil 工程和目标、检查编译或下载结果，以及排查调试器和下载超时。
---

# Keil 编译与烧写

使用本技能目录下的 `scripts/build_flash.ps1`。在 Windows 上使用 PowerShell 7.2 或更新版本的 `pwsh` 运行。参数和退出码见 [USAGE.md](USAGE.md)。

1. 从用户提供的工程路径、目标名称及运行目录确定要操作的项目。多工程或多目标时，分别用 `-Project` 和 `-Target` 消除歧义。先编译时加 `-BuildOnly`。用户明确要烧写已有产物时使用 `-FlashOnly`。
2. 烧写前确认目标板、调试器、工程中的下载算法和擦除设置。设备内若有标定或配置数据，确认它们已备份或可以恢复。只有在确认已连接的调试器无法被预检识别时才使用 `-SkipProbeCheck`。
3. 通过脚本退出码判定结果，并记录实际操作、目标和日志路径。退出码 `0` 表示请求的编译或下载成功。烧写成功依据下载日志中的校验签名。若用户还要确认应用启动，指定已有的串口采集文件 `-BootLog`，按项目定义的启动标志检查日志，并确认记录来自本次启动。
4. 修改脚本后运行 `scripts/selftest.ps1`。若修改了命令行、超时或重试行为，在 Windows 上跑 `scripts/regression.ps1`。两者均可用合成样本运行。
