#Requires -Version 7.2
# Keil 编译、烧写和日志判定。参数和退出码见 USAGE.md。

[CmdletBinding()]
param(
    [string]$Project,
    [string]$Target = "",
    [string]$Uv4,
    [string]$TempDir,
    [int]$Retries = 5,
    [int]$FlashKb = 0,
    [int]$BootWaitSec = 6,
    [int]$BuildTimeoutSec = 180,
    [int]$FlashTimeoutSec = 45,
    [string]$BootLog,
    [switch]$BuildOnly,
    [switch]$FlashOnly,
    [switch]$SkipProbeCheck,
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"

# ============================================================ 纯函数（可单测）

function Test-BuildLog {
    <# 至少有一条编译摘要，且每条摘要的错误数都为零。 #>
    param([string]$Text)
    if (-not $Text) { return $false }
    $summaries = [regex]::Matches($Text, '(?im)(?:^|[ \t]-[ \t]+)[ \t]*(\d+)[ \t]+Error\(s\),[ \t]*\d+[ \t]+Warning\(s\)')
    if ($summaries.Count -eq 0) { return $false }
    foreach ($summary in $summaries) {
        if ($summary.Groups[1].Value -notmatch '^0+$') { return $false }
    }
    return $true
}

function Get-BuildSize {
    <# 从日志里抠 "Program Size: Code=... RO-data=... RW-data=... ZI-data=..." #>
    param([string]$Text)
    if ($Text -match 'Program Size:\s*Code=(\d+)\s+RO-data=(\d+)\s+RW-data=(\d+)\s+ZI-data=(\d+)') {
        $code = [long]$Matches[1]; $ro = [long]$Matches[2]
        $rw = [long]$Matches[3];   $zi = [long]$Matches[4]
        return [pscustomobject]@{
            Code = $code; RO = $ro; RW = $rw; ZI = $zi
            Rom = $code + $ro + $rw
        }
    }
    return $null
}

function Test-FlashLog {
    <# 烧写是否成功。
       成功签名：Erase Done.Programming Done.Verify OK.Application running ...
       失败签名：Error: Flash Download failed / Target DLL has been cancelled / Internal DLL Error
       两个条件都要满足：有 Verify OK，且没有失败签名。 #>
    param([string]$Text)
    if (-not $Text) { return $false }
    if ($Text -match 'Flash Download failed|Target DLL has been cancelled|Internal DLL Error') {
        return $false
    }
    return ($Text -match 'Verify OK')
}

function Get-FlashFailReason {
    param([string]$Text)
    if (-not $Text) { return "日志为空" }
    # 优先取 "Error: ..." —— 比 "Internal DLL Error" 信息更全
    $m = [regex]::Match($Text, 'Error:[^\r\n]*')
    if ($m.Success) { return $m.Value.Trim() }
    $m = [regex]::Match($Text, 'Target DLL has been cancelled|Internal DLL Error')
    if ($m.Success) { return $m.Value.Trim() }
    if ($Text -notmatch 'Verify OK') { return "没有 Verify OK" }
    return "未知"
}

function Get-ImageEnd {
    <# 从 .map 里读执行域大小，算出镜像结束地址与 flash 余量。
       $FlashKb 为 0 时不报余量。 #>
    param([string]$MapPath, [int]$FlashKb = 0)
    if (-not (Test-Path -LiteralPath $MapPath -PathType Leaf)) { return $null }
    $line = Select-String -LiteralPath $MapPath -Pattern 'Execution Region ER_IROM1 \(Exec base: 0x([0-9A-Fa-f]+).*?\bSize: 0x([0-9A-Fa-f]+)' |
            Select-Object -First 1
    if (-not $line) { return $null }
    $m = $line.Matches[0]
    $base = [Convert]::ToInt64($m.Groups[1].Value, 16)
    $size = [Convert]::ToInt64($m.Groups[2].Value, 16)
    $end = $base + $size
    $result = [pscustomobject]@{ Base = $base; Size = $size; End = $end; Headroom = $null }
    if ($FlashKb -gt 0) {
        $result.Headroom = ($FlashKb * 1024) - ($end - $base)
    }
    return $result
}

# ============================================================ 环境探测

function Resolve-Uv4 {
    param([string]$Explicit)
    $configured = if ($Explicit) { $Explicit } else { $env:KEIL_UV4 }
    if ($configured) {
        if (Test-Path -LiteralPath $configured -PathType Leaf) {
            return (Resolve-Path -LiteralPath $configured).ProviderPath
        }
        throw "指定的 UV4 文件不存在：$configured"
    }

    $command = Get-Command UV4.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    $candidates = @(
        if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Keil_v5\UV4\UV4.exe' }
        if ($env:SystemDrive) {
            "$env:SystemDrive\Keil_v5\UV4\UV4.exe"
            "$env:SystemDrive\Keil\UV4\UV4.exe"
        }
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    throw "找不到 UV4.exe。用 -Uv4 指定，或设环境变量 KEIL_UV4。"
}

function Resolve-Project {
    param([string]$Explicit)
    if ($Explicit) {
        if ([IO.Path]::GetExtension($Explicit) -ne '.uvprojx' -or
            -not (Test-Path -LiteralPath $Explicit -PathType Leaf)) {
            throw "找不到 .uvprojx 工程文件：$Explicit"
        }
        return (Resolve-Path -LiteralPath $Explicit).ProviderPath
    }
    # 当前目录，或常见的 MDK-ARM 子目录
    # 注意：工程放在盘符根（X:\）时，Split-Path 的父目录是空串，Join-Path 会抛错，
    # 所以候选目录要逐个判断、不能一股脑塞进数组字面量里。
    $here = (Get-Location).Path
    $candidates = New-Object System.Collections.Generic.List[string]
    $candidates.Add($here)
    $candidates.Add((Join-Path $here "MDK-ARM"))
    $parent = Split-Path $here -Parent
    if ($parent) { $candidates.Add((Join-Path $parent "MDK-ARM")) }

    foreach ($dir in $candidates) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        $hits = @(Get-ChildItem -LiteralPath $dir -Filter '*.uvprojx' -File)
        if ($hits.Count -gt 1) { throw "目录中有多个工程，请用 -Project 指定：$dir" }
        if ($hits.Count -eq 1) { return $hits[0].FullName }
    }
    throw "找不到 .uvprojx。用 -Project 指定。"
}

function Resolve-Target {
    param([string]$ProjectPath, [string]$Explicit)
    $projectXml = [System.Xml.XmlDocument]::new()
    $reader = [System.Xml.XmlReader]::Create($ProjectPath)
    try { $projectXml.Load($reader) } finally { $reader.Dispose() }
    $targets = @($projectXml.SelectNodes('/Project/Targets/Target[normalize-space(TargetName)]'))
    if ($Explicit) {
        $targets = @($targets | Where-Object { $_.SelectSingleNode('TargetName').InnerText -ceq $Explicit })
    }
    if ($targets.Count -ne 1) {
        throw '无法唯一确定目标。用 -Target 指定工程中的目标名称。'
    }
    return ,$targets[0]
}

function Resolve-TempDir {
    param([string]$Explicit)
    $path = if ($Explicit) { $Explicit } else { Join-Path ([IO.Path]::GetTempPath()) 'keil-build' }
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path)
    return [IO.Directory]::CreateDirectory($resolved).FullName
}

function Get-TargetMapPath {
    param([string]$ProjectDir, [System.Xml.XmlElement]$TargetNode)
    $common = $TargetNode.SelectSingleNode('TargetOption/TargetCommonOption')
    if (-not $common) { return }
    $name = $common.SelectSingleNode('OutputName').InnerText
    if (-not $name) { return }
    $listing = $common.SelectSingleNode('ListingPath').InnerText
    if (-not $listing) { $listing = $common.SelectSingleNode('OutputDirectory').InnerText }
    if (-not $listing) { $listing = '.' }
    return [IO.Path]::GetFullPath([IO.Path]::Combine($listing, "$name.map"), $ProjectDir)
}

# ============================================================ 动作

function Test-DebugProbe {
    <# 找调试器。找不到时 UV4 -f 会弹模态框「No Debug Unit Device found」，
       而那个框没有任何命令行开关能关掉 —— 自动化会永远等下去。
       所以烧写前先自己查一遍，没有就直接失败，不进 UV4。 #>
    $patterns = 'CMSIS-?DAP|DAPLink|ST-?Link|J-?Link|mbed|CMSIS'
    $hits = @()
    try {
        $hits = Get-CimInstance Win32_PnPEntity -Filter 'Present = TRUE' -ErrorAction Stop |
                Where-Object { $_.Name -and $_.Name -match $patterns } |
                ForEach-Object { $_.Name }
    } catch { }

    # 有些探针使用通用设备名称，识别信息只出现在 USB 总线报告的描述中。
    try {
        $usb = Get-PnpDevice -PresentOnly -ErrorAction Stop |
               Where-Object { $_.InstanceId -like 'USB\*' }
        foreach ($d in $usb) {
            $desc = $null
            try {
                $desc = (Get-PnpDeviceProperty -InstanceId $d.InstanceId `
                         -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc' -ErrorAction Stop).Data
            } catch { }
            if ($desc -and ($desc -match $patterns)) {
                $hits += "$desc（$($d.InstanceId)）"
            }
        }
    } catch { }
    return $hits | Select-Object -Unique
}

function Get-DialogText {
    <# 读取某个进程（UV4）的窗口与子控件文字。

       Keil 的模态对话框（例如 "No Debug Unit Device found"）只画在 GUI 上，
       -o 指定的日志里什么都没有 —— 光看日志只能知道"进程不退"，不知道原因。
       这里把窗口标题和子控件文本抓出来，超时时就能报出真正的错误。 #>
    param([int]$ProcessId)

    if (-not ("KeilDialogReader" -as [type])) {
        Add-Type @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class KeilDialogReader {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();

    static string TextOf(IntPtr h) {
        var sb = new StringBuilder(512);
        GetWindowText(h, sb, 512);
        return sb.ToString();
    }

    static void Collect(IntPtr h, List<string> into) {
        string t = TextOf(h);
        if (t.Length > 0) into.Add(t);
        EnumChildWindows(h, (ch, l) => {
            string childText = TextOf(ch);
            if (childText.Length > 0) into.Add(childText);
            return true;
        }, IntPtr.Zero);
    }

    public static List<string> Texts(uint pid) {
        var result = new List<string>();

        // 优先只读前台窗口：模态对话框就是当前前台，这样不会混进 µVision 主窗口的
        // 标题、菜单、输出窗格。
        IntPtr fg = GetForegroundWindow();
        uint fgPid;
        GetWindowThreadProcessId(fg, out fgPid);
        if (fgPid == pid && fg != IntPtr.Zero) {
            Collect(fg, result);
            if (result.Count > 0) return result;
        }

        // 退路：枚举该进程所有可见窗口
        EnumWindows((h, l) => {
            uint p;
            GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h)) Collect(h, result);
            return true;
        }, IntPtr.Zero);
        return result;
    }
}
"@
    }

    try { return @([KeilDialogReader]::Texts([uint32]$ProcessId)) } catch { return @() }
}

function Select-DialogLines {
    <# 从抓到的窗口文字里挑出有用的：去掉按钮标签、主窗口标题、µVision 的输出窗格。 #>
    param($Lines)
    $buttons = '^(确定|取消|是|否|关闭|OK|Cancel|Close|Yes|No|&OK|&Cancel)$'
    $panes   = '^(Command\b|ASSIGN\b|Build |Load |Program Size)'
    $chrome  = '^(Menu Bar|File|Edit|View|Project|Flash|Debug|Peripherals|Tools|SVCS|Window|Help)$'
    return @($Lines) | Where-Object {
        $t = "$_".Trim()
        $t -and
        ($t -notmatch $buttons) -and
        ($t -notmatch $panes) -and
        ($t -notmatch $chrome) -and
        ($t -ne '>') -and
        ($t -notmatch '\.uvprojx')
    } | Select-Object -First 4
}

function Invoke-Keil {
    param(
        [string]$Uv4Path, [string[]]$Arguments, [string]$LogPath, [int]$TimeoutSec,
        [string]$ProjectDir, [string]$RunDir
    )
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new($Uv4Path)
    $startInfo.UseShellExecute = $false
    $startInfo.WorkingDirectory = $ProjectDir
    $startInfo.Environment['TEMP'] = $RunDir
    $startInfo.Environment['TMP'] = $RunDir
    foreach ($argument in $Arguments) { $startInfo.ArgumentList.Add($argument) }

    $p = [System.Diagnostics.Process]::Start($startInfo)
    $timedOut = $false
    $dialog = @()
    try {
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            $timedOut = $true
            try { $dialog = Get-DialogText -ProcessId $p.Id } catch { }
            try { $p.Kill($true) } catch { if (-not $p.HasExited) { throw } }
            if (-not $p.WaitForExit(5000)) { throw "UV4 进程未能结束（PID $($p.Id)）" }
        }
        $code = $p.ExitCode
    } finally {
        $p.Dispose()
    }
    $text = if (Test-Path -LiteralPath $LogPath -PathType Leaf) {
        Get-Content -LiteralPath $LogPath -Raw -ErrorAction SilentlyContinue
    } else { '' }
    return [pscustomobject]@{
        Code = $code; Text = $text; Log = $LogPath; TimedOut = $timedOut; Dialog = $dialog
    }
}

function Write-Step {
    param([string]$Text)
    if (-not $Quiet) { Write-Host ""; Write-Host "== $Text" -ForegroundColor Cyan }
}

# ============================================================ 主流程

function Invoke-Main {
    try {
        if (-not $IsWindows) { throw '需要 Windows 上的 PowerShell 7.2 或更高版本。' }
        if ($BuildOnly -and $FlashOnly) { throw '-BuildOnly 与 -FlashOnly 不能同时使用。' }
        if ($Retries -lt 1 -or $FlashKb -lt 0 -or $BootWaitSec -lt 0 -or
            $BuildTimeoutSec -lt 1 -or $BuildTimeoutSec -gt 2147483 -or
            $FlashTimeoutSec -lt 1 -or $FlashTimeoutSec -gt 2147483) {
            throw '重试次数至少为 1，容量和启动等待不得为负数，超时须为 1–2147483 秒。'
        }
        $uv4 = Resolve-Uv4 -Explicit $Uv4
        $proj = Resolve-Project -Explicit $Project
        $projDir = Split-Path -LiteralPath $proj
        $targetNode = Resolve-Target -ProjectPath $proj -Explicit $Target
        $tgt = $targetNode.SelectSingleNode('TargetName').InnerText
        $tmp = Resolve-TempDir -Explicit $TempDir
        $runName = '{0:yyyyMMdd-HHmmss}-{1}' -f (Get-Date), [guid]::NewGuid().ToString('N')
        $runDir = [IO.Directory]::CreateDirectory((Join-Path $tmp $runName)).FullName
    } catch {
        Write-Host "环境错误：$($_.Exception.Message)" -ForegroundColor Red
        return 3
    }

    if (-not $Quiet) {
        Write-Host "UV4    $uv4"
        Write-Host "工程   $proj"
        Write-Host "目标   $tgt"
        Write-Host "日志   $runDir"
    }

    $targetArgs = @('-t', $tgt)

    # ---- 编译 ----
    if (-not $FlashOnly) {
        Write-Step "编译"
        $buildLog = Join-Path $runDir 'build.log'
        try {
            $r = Invoke-Keil -Uv4Path $uv4 -LogPath $buildLog -TimeoutSec $BuildTimeoutSec `
                 -ProjectDir $projDir -RunDir $runDir `
                 -Arguments (@('-b', $proj) + $targetArgs + @('-o', $buildLog))
        } catch {
            Write-Host "   编译调用失败：$($_.Exception.Message)" -ForegroundColor Red
            return 1
        }
        if ($r.TimedOut) {
            Write-Host "   编译超时（${BuildTimeoutSec}s 未退出），已强制结束 UV4" -ForegroundColor Red
            $lines = Select-DialogLines $r.Dialog
            if ($lines.Count -gt 0) {
                Write-Host "     窗口内容：" -ForegroundColor Yellow
                $lines | ForEach-Object { Write-Host "       $_" -ForegroundColor DarkYellow }
            }
            Write-Host "   日志 $buildLog" -ForegroundColor DarkGray
            return 1
        }
        $size = Get-BuildSize -Text $r.Text
        if ($size) {
            Write-Host ("   Code={0}  RO={1}  RW={2}  ZI={3}   ROM 合计 {4:N0} B" -f `
                $size.Code, $size.RO, $size.RW, $size.ZI, $size.Rom)
        } else {
            Write-Host '   编译日志没有 Program Size（增量构建时可能省略）' -ForegroundColor DarkGray
        }
        if ($r.Code -notin @(0, 1) -or -not (Test-BuildLog -Text $r.Text)) {
            Write-Host "   编译失败（exit=$($r.Code)）" -ForegroundColor Red
            ($r.Text -split "`r?`n") | Where-Object { $_ -match 'error|Error' } |
                Select-Object -First 10 | ForEach-Object { Write-Host "     $_" -ForegroundColor DarkRed }
            Write-Host "   日志 $buildLog" -ForegroundColor DarkGray
            return 1
        }
        Write-Host "   编译通过（0 error）" -ForegroundColor Green

        $img = $null
        try {
            $map = Get-TargetMapPath -ProjectDir $projDir -TargetNode $targetNode
            if ($map) { $img = Get-ImageEnd -MapPath $map -FlashKb $FlashKb }
        } catch {
            Write-Warning "无法读取当前目标的 map：$($_.Exception.Message)"
        }
        if ($img) {
            $msg = '   ER_IROM1 结束地址 0x{0:X8}（{1:N0} B）' -f $img.End, $img.Size
            if ($null -ne $img.Headroom) { $msg += '，参考余量 {0:N0} B' -f $img.Headroom }
            Write-Host $msg
            if ($null -ne $img.Headroom -and $img.Headroom -lt 0) {
                Write-Warning 'ER_IROM1 大小超过 -FlashKb 给出的参考容量。'
            }
        } elseif ($FlashKb -gt 0) {
            Write-Warning '当前目标的 map 缺失或没有 ER_IROM1，无法估算余量。'
        }
    }

    if ($BuildOnly) { return 0 }

    # ---- 烧写（坑 2：会随机失败，重试）----
    Write-Step "烧写"

    # 坑 4：调试器没接时 UV4 会弹模态框，而且没有命令行开关能关 —— 提前自己查
    if (-not $SkipProbeCheck) {
        $probe = Test-DebugProbe
        if (-not $probe -or @($probe).Count -eq 0) {
            Write-Host "   没检测到调试器（CMSIS-DAP / ST-Link / J-Link）" -ForegroundColor Red
            Write-Host "   UV4 -f 找不到调试单元时会弹「No Debug Unit Device found」模态框，" -ForegroundColor DarkGray
            Write-Host "   那个框不能从命令行关掉，自动化会一直等在那里。插好再试；" -ForegroundColor DarkGray
            Write-Host "   确实要让 UV4 自己去撞，加 -SkipProbeCheck（不推荐）。" -ForegroundColor DarkGray
            return 4
        }
        Write-Host ("   调试器: " + (@($probe) -join " / "))
    }

    $ok = $false
    $last = $null
    for ($i = 1; $i -le $Retries; $i++) {
        $flashLog = Join-Path $runDir "flash_$i.log"
        if ($i -gt 1) { Start-Sleep -Seconds 2 }
        try {
            $r = Invoke-Keil -Uv4Path $uv4 -LogPath $flashLog -TimeoutSec $FlashTimeoutSec `
                 -ProjectDir $projDir -RunDir $runDir `
                 -Arguments (@('-f', $proj) + $targetArgs + @('-o', $flashLog))
        } catch {
            Write-Host "   烧写调用失败：$($_.Exception.Message)" -ForegroundColor Red
            return 2
        }
        if ($r.TimedOut) {
            Write-Host "   第 $i/$Retries 次超时（${FlashTimeoutSec}s 未退出），已强制结束 UV4" -ForegroundColor Yellow
            $lines = Select-DialogLines $r.Dialog
            if ($lines.Count -gt 0) {
                Write-Host "     窗口内容：" -ForegroundColor Yellow
                $lines | ForEach-Object { Write-Host "       $_" -ForegroundColor DarkYellow }
            } else {
                Write-Host "     没抓到窗口文字（不是弹窗，可能是调用本身卡住）" -ForegroundColor DarkGray
            }
            $last = $flashLog
            continue
        }
        if (Test-FlashLog -Text $r.Text) {
            Write-Host "   第 $i 次成功（Verify OK）" -ForegroundColor Green
            $ok = $true
            break
        }
        $reason = Get-FlashFailReason -Text $r.Text
        Write-Host "   第 $i/$Retries 次失败：$reason" -ForegroundColor Yellow
        $last = $flashLog
    }

    if (-not $ok) {
        Write-Host "   烧写失败（已重试 $Retries 次）" -ForegroundColor Red
        if ($last) { Write-Host "   日志 $last" -ForegroundColor DarkGray }
        return 2
    }

    # ---- 等待后可选打印已有串口日志的末尾 ----
    if ($BootWaitSec -gt 0) {
        Write-Host "   等待 ${BootWaitSec}s 让目标板启动..."
        Start-Sleep -Seconds $BootWaitSec
    }

    if ($BootLog) {
        if (Test-Path -LiteralPath $BootLog -PathType Leaf) {
            Write-Step "启动日志（$BootLog 末尾 15 行）"
            try {
                Get-Content -LiteralPath $BootLog -Tail 15 | ForEach-Object { Write-Host "   $_" }
            } catch {
                Write-Warning "无法读取启动日志：$($_.Exception.Message)"
            }
        } else {
            Write-Host "   -BootLog 指定的文件不存在：$BootLog" -ForegroundColor Yellow
        }
    }

    Write-Host ""
    Write-Host "完成" -ForegroundColor Green
    return 0
}

# 允许被 dot-source（selftest.ps1 要单独测判定函数而不跑主流程）
if ($MyInvocation.InvocationName -ne '.') {
    exit (Invoke-Main)
}
