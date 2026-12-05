# 用法

## 准备

- 在 Windows 上安装 PowerShell 7.2 或更新版本，并用 `pwsh` 运行。
- 安装 Keil MDK µVision 与工程所需的编译器、设备包及 Flash 下载算法。先在 µVision 中确认工程设置。烧写需要目标板及匹配的调试器和驱动。
- 如果目标 Flash 中有需要保留的数据，先根据工程的擦除设置和芯片的扇区布局确认备份及恢复方式。每块板和每个工程的构建产物应由单个任务占用。

## 运行

在本仓库目录执行以下示例。也可以从工程目录调用脚本的绝对路径。

```powershell
$script = '.\scripts\build_flash.ps1'
$project = 'C:\Projects\Demo\MDK-ARM\Demo.uvprojx'
$env:KEIL_UV4 = 'C:\Keil_v5\UV4\UV4.exe'

& $script -Project $project -BuildOnly
& $script -Project $project -Target 'Debug Board'
& $script -Project $project -Target 'Debug Board' -FlashOnly
& $script -Project $project -Target 'Debug Board' -BootLog 'C:\Projects\Demo\out\serial.log'
```

默认先编译，再预检调试器、下载并等待目标板启动。`-FlashOnly` 使用所选目标已有的产物及工程下载设置。`-BootLog` 可用于查看外部串口采集程序生成的日志末尾 15 行。应用启动结果需要按工程定义的标志及时间判断。

## 参数

| 参数 | 默认值 | 用法 |
|---|---|---|
| `-Project` | 自动查找 | 依次查当前目录、当前目录下的 `MDK-ARM`、上一级目录下的 `MDK-ARM`。首个含工程的目录有多个 `.uvprojx` 时，请显式指定。 |
| `-Target` | 工程中唯一的目标 | 多目标工程须指定完整目标名，区分大小写。 |
| `-Uv4` | 自动查找 | 优先使用显式路径，其次 `KEIL_UV4`、`PATH`、本地应用数据目录下的 `Keil_v5`，最后是系统盘根目录下的 `Keil_v5` 或 `Keil`。显式配置的文件路径无效时返回环境错误。 |
| `-TempDir` | 系统临时目录下的 `keil-build` | 每次运行创建唯一的子目录，保存 `build.log` 和 `flash_N.log`，同时用作该次 µVision 子进程的 `TEMP`、`TMP`。日志保留在本地。 |
| `-BuildOnly` | 关闭 | 只编译。 |
| `-FlashOnly` | 关闭 | 只烧写已有的构建产物。与 `-BuildOnly` 互斥。 |
| `-Retries` | `5` | 烧写最多尝试次数，含首次。至少为 1，重试间隔 2 秒。 |
| `-BuildTimeoutSec` | `180` | 单次编译超时，范围 1–2147483 秒。 |
| `-FlashTimeoutSec` | `45` | 每次下载超时，范围 1–2147483 秒。 |
| `-FlashKb` | `0` | 正值按 KiB 估算当前目标 `ER_IROM1` 余量，负余量会报警。结果仅供参考，下载仍按工程配置执行。 |
| `-BootWaitSec` | `6` | 成功下载后等待的秒数，允许 `0`。 |
| `-BootLog` | 无 | 等待后读取指定文件末尾 15 行，缺失或读取失败时提示。 |
| `-SkipProbeCheck` | 关闭 | 已确认调试器连接但名称无法识别时可跳过 Windows 设备预检。下载超时仍然生效。 |
| `-Quiet` | 关闭 | 隐藏环境概览和步骤标题，保留结果、警告和错误。 |

容量报告在编译成功后读取当前目标的 `.map`。脚本按工程的 `ListingPath` 和 `OutputName` 定位，缺省依次回退到 `OutputDirectory` 和工程目录。报告基于 `ER_IROM1` 的执行地址及大小。若工程使用其他区域名称、多个内存区域或保留数据区，请用工程自己的链接布局核算。

## 结果

| 退出码 | 含义 |
|---|---|
| `0` | 请求的编译或烧写步骤成功。 |
| `1` | 编译失败、超时或无法调用 µVision 编译。 |
| `2` | 烧写失败、超时或无法调用 µVision 烧写。 |
| `3` | 工程、目标、路径或参数组合无效，或环境初始化失败。 |
| `4` | Windows 设备预检未匹配到调试器。 |

编译要求 µVision 返回 `0` 或 `1`，且日志的编译摘要错误数为零。烧写要求日志含 `Verify OK`，且没有 `Flash Download failed`、`Target DLL has been cancelled` 或 `Internal DLL Error`。设备预检按名称和 USB 描述匹配，目标板连接状态及下载结果由实际运行确定。调用时可通过 `$LASTEXITCODE` 读取脚本结果。

## 自测

```powershell
pwsh -NoProfile -File .\scripts\selftest.ps1
pwsh -NoProfile -File .\scripts\regression.ps1
```

自测覆盖合成日志和 map。Windows 回归使用系统 .NET Framework 的 C# 编译器构建临时 µVision 替身，覆盖命令行和进程行为。实际板卡、探针及 µVision 版本需要现场验证。

[常见问题](references/LESSONS.md) · [µVision 命令行手册](https://www.keil.com/support/man/docs/uv4/uv4_commandline.asp)
