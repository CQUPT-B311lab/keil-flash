#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw '需要 Windows。' }

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) { throw '找不到 .NET Framework C# 编译器。' }

$root = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) "keil regression [$([guid]::NewGuid())]")).FullName
$runner = Join-Path $PSScriptRoot 'build_flash.ps1'
$exe = Join-Path $root 'fake UV4.exe'
$project = Join-Path $root 'test board.uvprojx'
$logs = Join-Path $root 'output logs [tests]'
$source = Join-Path $root 'Fake.cs'

function Check-Run {
    param([string]$Name, [int]$ExpectedCode, [hashtable]$Options, [string]$ExpectedOutput)
    $output = (& $runner -Uv4 $exe -TempDir $logs -BootWaitSec 0 @Options 6>&1 3>&1 | Out-String)
    if ($LASTEXITCODE -ne $ExpectedCode -or ($ExpectedOutput -and $output -notmatch $ExpectedOutput)) {
        throw "$Name failed (exit=$LASTEXITCODE, expected=$ExpectedCode)`n$output"
    }
    Write-Host "PASS $Name"
}

try {
    Set-Content -LiteralPath $source -Encoding utf8 @'
using System;
using System.IO;
using System.Threading;

public static class FakeKeil {
    public static int Main(string[] args) {
        if (args.Length != 6 || !File.Exists(args[1]) || args[2] != "-t" || args[4] != "-o" ||
            Directory.GetCurrentDirectory() != Path.GetDirectoryName(args[1]) ||
            Environment.GetEnvironmentVariable("TEMP") != Path.GetDirectoryName(args[5]) ||
            Environment.GetEnvironmentVariable("TMP") != Path.GetDirectoryName(args[5])) {
            return 99;
        }
        string target = args[3];
        string log = args[5];
        if (target == "Timeout target") {
            File.WriteAllText(log, "Verify OK");
            Thread.Sleep(30000);
            return 0;
        }
        if (args[0] == "-b") {
            int errors = target == "Ten errors" ? 10 : 0;
            File.WriteAllText(log, "\"Fake.axf\" - " + errors + " Error(s), 1 Warning(s).");
            return target == "Fatal exit" ? 3 : 1;
        }
        if (args[0] == "-f") {
            bool fail = target == "Flash fails" || Path.GetFileName(log) == "flash_1.log";
            File.WriteAllText(log, fail ? "Verify OK\nError: Flash Download failed" : "Verify OK");
            return 0;
        }
        return 98;
    }
}
'@
    & $csc /nologo /target:exe "/out:$exe" $source
    if ($LASTEXITCODE -ne 0) { throw '无法编译 µVision 替身。' }

    Set-Content -LiteralPath $project @'
<Project><Targets>
  <Target><TargetName>Board &amp; Debug</TargetName><TargetOption><TargetCommonOption>
    <OutputName>this board</OutputName><ListingPath>List [Debug]</ListingPath>
  </TargetCommonOption></TargetOption></Target>
  <Target><TargetName>Ten errors</TargetName></Target>
  <Target><TargetName>Fatal exit</TargetName></Target>
  <Target><TargetName>Flash fails</TargetName></Target>
  <Target><TargetName>Timeout target</TargetName></Target>
</Targets></Project>
'@
    $listing = [IO.Directory]::CreateDirectory((Join-Path $root 'List [Debug]')).FullName
    Set-Content -LiteralPath (Join-Path $listing 'this board.map') 'Execution Region ER_IROM1 (Exec base: 0x08000000, Size: 0x00000400)'
    Set-Content -LiteralPath (Join-Path $root 'unrelated.map') 'Execution Region ER_IROM1 (Exec base: 0x08000000, Size: 0x0000F000)'
    $bootLog = Join-Path $root 'serial [test].log'
    Set-Content -LiteralPath $bootLog 'synthetic boot line'

    Push-Location -LiteralPath $root
    try {
        Check-Run 'ambiguous target' 3 @{ BuildOnly = $true }
        Check-Run 'mutually exclusive modes' 3 @{ BuildOnly = $true; FlashOnly = $true }
        Check-Run 'literal paths, XML target, warning exit, and target map' 0 `
            @{ BuildOnly = $true; Target = 'Board & Debug'; FlashKb = 1 } '0x08000400'
        Check-Run 'false success with ten build errors' 1 @{ BuildOnly = $true; Target = 'Ten errors' } 'exit=1'
        Check-Run 'fatal native build exit with zero-error summary' 1 @{ BuildOnly = $true; Target = 'Fatal exit' } 'exit=3'
        Check-Run 'combined build, flash retry, and boot log' 0 `
            @{ Project = $project; Target = 'Board & Debug'; SkipProbeCheck = $true; Retries = 2; BootLog = $bootLog } `
            '(?s)第 2 次成功.*synthetic boot line'
        Check-Run 'flash failure overrides Verify OK and native exit zero' 2 `
            @{ FlashOnly = $true; Target = 'Flash fails'; SkipProbeCheck = $true; Retries = 1 } 'Flash Download failed'
        Check-Run 'flash timeout overrides Verify OK' 2 `
            @{ FlashOnly = $true; Target = 'Timeout target'; SkipProbeCheck = $true; Retries = 1; FlashTimeoutSec = 1 } '超时'
        if (@(Get-ChildItem -LiteralPath $logs -Directory).Count -ne 6) { throw 'Unexpected run-log directory count.' }
    } finally {
        Pop-Location
    }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
exit 0
