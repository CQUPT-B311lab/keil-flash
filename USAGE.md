# 使用、配置与 CI 接入

## 准备

- 在 Windows 上使用 PowerShell 7.2 或更新版本的 `pwsh`。
- 在运行脚本的机器上安装 Keil MDK µVision，以及工程需要的编译器、许可证和设备包。
- 烧写前在 µVision 中确认目标的调试器、Flash 下载算法、擦除和复位设置，并接上目标板及配有驱动的调试器。根据工程的擦除设置和芯片的扇区布局，备份需要保留的标定或配置数据。

## 使用

在本仓库目录运行。将示例工程路径和目标名换成实际值。也可在工程目录用脚本的绝对路径调用。

```powershell
$script = '.\scripts\build_flash.ps1'
$project = 'C:\Projects\Demo\MDK-ARM\Demo.uvprojx'
$target = 'Debug Board'

# 仅编译
& $script -Project $project -Target $target -BuildOnly

# 编译后烧写
& $script -Project $project -Target $target

# 烧写工程现有产物，打印外部串口采集日志的末尾
& $script -Project $project -Target $target -FlashOnly -BootLog 'C:\Projects\Demo\out\serial.log'
```

默认先编译，成功后预检调试器并烧写。`-FlashOnly` 跳过编译，µVision 按所选目标的工程设置使用已有产物。烧写成功后，脚本按 `-BootWaitSec` 等待，再按需打印 `-BootLog` 的末尾 15 行。由外部程序负责串口采集。验证应用启动时，请按工程定义的启动标志和时间确认日志属于本次启动。

## 配置

| 参数 | 默认值 | 用法 |
|---|---|---|
| `-Project <路径>` | 自动查找 | 依次查当前目录、当前目录下的 `MDK-ARM`、上一级目录下的 `MDK-ARM`。首个含 `.uvprojx` 的目录必须只有一个工程，否则显式指定文件。 |
| `-Target <名称>` | 工程中唯一的非空目标名 | 多目标工程须指定完整目标名，区分大小写。 |
| `-Uv4 <路径>` | 自动查找 | 按下文顺序定位 `UV4.exe`。 |
| `-TempDir <路径>` | 系统临时目录下的 `keil-build` | 每次运行创建名为 `yyyyMMdd-HHmmss-<GUID>` 的子目录，用于保存日志，并作为 µVision 子进程的 `TEMP`、`TMP`。 |
| `-BuildOnly` | 关闭 | 只编译，跳过调试器预检和烧写。 |
| `-FlashOnly` | 关闭 | 跳过编译，只烧写已有产物。与 `-BuildOnly` 互斥。 |
| `-Retries <整数>` | `5` | 烧写最多尝试次数，含首次。至少为 1，两次尝试之间等待 2 秒。 |
| `-BuildTimeoutSec <整数>` | `180` | 单次编译超时，范围 1–2147483 秒。 |
| `-FlashTimeoutSec <整数>` | `45` | 每次烧写超时，范围 1–2147483 秒。 |
| `-FlashKb <整数>` | `0` | 大于零时按 KiB 提供 `ER_IROM1` 的参考容量，允许 `0`。配置仅影响容量报告。 |
| `-BootWaitSec <整数>` | `6` | 烧写成功后等待的秒数，`0` 表示立即继续。 |
| `-BootLog <路径>` | 无 | 烧写成功并等待后，打印该文件末尾 15 行。文件缺失或读取失败时会提示，退出码仍为 `0`。 |
| `-SkipProbeCheck` | 关闭 | 已确认连接的调试器无法被 Windows 预检识别时，可跳过预检。烧写超时仍然生效。 |
| `-Quiet` | 关闭 | 隐藏路径、目标和日志目录概览，以及各步骤标题。仍显示执行结果、警告和错误。 |

`UV4.exe` 按 `-Uv4`、环境变量 `KEIL_UV4`、`PATH`、`%LOCALAPPDATA%\Keil_v5\UV4\UV4.exe`、`%SystemDrive%\Keil_v5\UV4\UV4.exe`、`%SystemDrive%\Keil\UV4\UV4.exe` 的顺序确定。`-Uv4` 或 `KEIL_UV4` 指定的文件不存在时，直接返回 `3`。可以在当前 PowerShell 会话设置 `$env:KEIL_UV4 = 'C:\Keil_v5\UV4\UV4.exe'`，然后省略 `-Uv4`。

显式传入的相对路径基于调用脚本时的当前目录。µVision 子进程在 `.uvprojx` 所在目录运行。若 Windows 临时路径不适合当前 µVision 安装，可用 `-TempDir` 指定可写目录。

## 结果和日志

| 退出码 | 含义 |
|---|---|
| `0` | 请求的编译或烧写步骤成功。 |
| `1` | 编译失败、超时或无法调用 µVision 编译。 |
| `2` | 烧写尝试耗尽，或 µVision 烧写调用失败。 |
| `3` | 环境初始化失败，例如找不到 µVision、工程或唯一目标，或已绑定的参数组合或数值无效。 |
| `4` | 烧写前的 Windows 设备预检未匹配到调试器。 |

PowerShell 的启动、版本检查和参数绑定错误由宿主处理。自动化应将任何非零退出码视为失败。

- **编译**要求 µVision 返回 `0` 或 `1`，且日志中至少有一条编译摘要，每条摘要的错误数均为零。若日志包含 `Program Size`，脚本显示 `Code`、`RO`、`RW`、`ZI` 和 ROM 合计（`Code + RO + RW`）。成功后，从当前目标的 `<OutputName>.map` 读取首个 `ER_IROM1`，显示执行基址加区域大小所得的结束地址。map 的目录由 `ListingPath` 决定，该值为空时用 `OutputDirectory`，两者都为空时用工程目录。`-FlashKb` 大于零时，参考余量等于 `FlashKb × 1024 − ER_IROM1 大小`。余量为负或缺少可用区域时会提示。自定义链接布局、多区域和保留扇区应按工程的内存布局核算。
- **烧写**预检按 Windows 设备名称和 USB 总线描述匹配 CMSIS-DAP、DAPLink、ST-Link、J-Link、mbed 等标识。它只检查可识别的设备是否存在。每次在超时前退出的烧写调用以日志判定结果，要求有 `Verify OK`，且没有 `Flash Download failed`、`Target DLL has been cancelled` 或 `Internal DLL Error`。µVision 的烧写退出码不参与该判定。日志未通过或超时后会继续尝试，调用异常则立即返回 `2`。
- **超时**时脚本尝试读取可见的 µVision 窗口文字，再终止进程树。窗口文字能否读到取决于 runner 的桌面会话。烧写校验完成和应用启动是两个结果，应用启动由外部检查判定。
- **日志**由 µVision 写入运行目录下的 `build.log` 和每次尝试的 `flash_1.log`、`flash_2.log` 等。步骤未运行或 µVision 未写日志时，相应文件可能不存在。脚本保留运行目录，需由调用方按需归档或清理。

## CI 和工具接入

在已装好 µVision 及项目依赖的 Windows runner 上调用 `pwsh -NoProfile -File`。只验证构建时加 `-BuildOnly`。跑烧写任务时将 runner 连接到目标板，并按板卡和工程输出目录串行调度任务。独立日志目录只隔离日志和 µVision 临时文件。CI 总超时应覆盖编译、全部烧写尝试、两次尝试之间的等待、启动等待，以及环境探测和进程清理开销。

以下 PowerShell 步骤在仓库根目录运行。将示例路径和目标名换成 runner 上的实际值。配置 CI 在步骤成功或失败时均归档 `artifacts/keil`。

```powershell
$artifacts = Join-Path $PWD 'artifacts/keil'
$null = New-Item -ItemType Directory -Path $artifacts -Force
$keilArgs = @(
    '-Project', 'C:\Projects\Demo\MDK-ARM\Demo.uvprojx'
    '-Target', 'Debug Board'
    '-Uv4', 'C:\Keil_v5\UV4\UV4.exe'
    '-TempDir', $artifacts
    '-BuildOnly'
)
$PSNativeCommandUseErrorActionPreference = $false
pwsh -NoProfile -File .\scripts\build_flash.ps1 @keilArgs
exit $LASTEXITCODE
```

同一 `pwsh` 会话中的 PowerShell 工具也可用 `& $script @params` 调用，其中 `$params` 是参数名和值组成的哈希表。调用后立即保存 `$LASTEXITCODE`。脚本输出供人阅读，通过 `Write-Host`（信息流 6）和 `Write-Warning`（警告流 3）显示。同进程若需捕获这两类输出，可用 `& $script @params 6>&1 3>&1`。工具应以退出码分支，并从指定的 `-TempDir` 收集文件。控制台输出没有 JSON 或稳定的文本字段。保留默认输出可直接看到单次运行目录。并行任务若要单独归档，各自传入独立的 `-TempDir`。

## 自测

```powershell
pwsh -NoProfile -File .\scripts\selftest.ps1
pwsh -NoProfile -File .\scripts\regression.ps1
```

自测使用合成日志和 map。Windows 回归使用系统 .NET Framework C# 编译器构建临时 µVision 替身，验证命令行和进程行为。实际烧写还需用目标板、调试器和所用 µVision 版本验证。

[常见问题](references/LESSONS.md) · [µVision 命令行手册](https://www.keil.com/support/man/docs/uv4/uv4_commandline.asp)
