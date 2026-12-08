# keil-flash

在 Windows 上从命令行编译和烧写 Keil MDK `.uvprojx` 工程。脚本提供下载重试、超时和独立的运行日志。

需要 Windows、PowerShell 7.2 或更新版本，以及已配置的 Keil MDK µVision。下载需要工程对应的调试器和目标板。

在本仓库目录执行以下命令，将示例路径换成你的工程路径。多目标工程需加 `-Target '目标名称'`。

```powershell
pwsh -NoProfile -File .\scripts\build_flash.ps1 -Project 'C:\Projects\Demo\Demo.uvprojx' -BuildOnly
```

[使用、配置与 CI 接入](USAGE.md) · [Agent Skill](SKILL.md)

采用 [MIT 许可证](LICENSE)。详见 [来源与授权](PROVENANCE.md)。
