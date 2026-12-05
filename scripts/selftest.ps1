#Requires -Version 7.2
# 使用合成样本测试日志判定和 map 解析。

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "build_flash.ps1")

$fail = 0
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = "")
    if ($Ok) { Write-Host ("  PASS {0,-26} {1}" -f $Name, $Detail) -ForegroundColor Green }
    else { Write-Host ("  FAIL {0,-26} {1}" -f $Name, $Detail) -ForegroundColor Red; $script:fail++ }
}

# ---- 编译日志样本 ----
$buildOk = @'
Build target 'Demo'
compiling status.c...
linking...
Program Size: Code=512 RO-data=64 RW-data=32 ZI-data=128
"Demo\Demo.axf" - 0 Error(s), 1 Warning(s).
'@

$buildBad = @'
compiling status.c...
status.c(5): error: invalid initializer
"Demo\Demo.axf" - 1 Error(s), 0 Warning(s).
'@

# ---- 烧写日志样本 ----
$flashOk = @'
Load "Demo\Demo.axf"
Erase Done.Programming Done.Verify OK.Application running ...
'@

$flashBad = @'
Internal DLL Error
Error: Flash Download failed  -  Target DLL has been cancelled
'@

# ---- .map 样本 ----
$mapText = @'
    Execution Region ER_IROM1 (Exec base: 0x08000000, Load base: 0x08000000, Size: 0x00000400, Max: 0x00001000, ABSOLUTE)
'@

Write-Host "== 编译判定 =="
Check "成功日志 → true" (Test-BuildLog -Text $buildOk)
Check "失败日志 → false" (-not (Test-BuildLog -Text $buildBad))
Check "10 个错误 → false" (-not (Test-BuildLog -Text ($buildBad.Replace('1 Error(s)', '10 Error(s)'))))
Check "混合摘要 → false" (-not (Test-BuildLog -Text "$buildOk`n$buildBad"))
Check "空日志 → false" (-not (Test-BuildLog -Text ""))

$size = Get-BuildSize -Text $buildOk
Check "解析 Program Size" ($null -ne $size -and $size.Rom -eq 608) ("ROM=" + $(if ($size) { $size.Rom } else { "null" }))

Write-Host ""
Write-Host "== 烧写判定 =="
Check "Verify OK → true" (Test-FlashLog -Text $flashOk)
Check "DLL cancelled → false" (-not (Test-FlashLog -Text $flashBad))
Check "校验和失败签名共存 → false" (-not (Test-FlashLog -Text "$flashOk`n$flashBad"))
Check "空日志 → false" (-not (Test-FlashLog -Text ""))
Check "失败原因可读" ((Get-FlashFailReason -Text $flashBad) -match 'cancelled') (Get-FlashFailReason -Text $flashBad)

Write-Host ""
Write-Host "== .map 解析 =="
$tmpMap = Join-Path ([System.IO.Path]::GetTempPath()) ("keil_selftest_{0}.map" -f (Get-Random))
Set-Content -Path $tmpMap -Value $mapText -Encoding ascii
try {
    $img = Get-ImageEnd -MapPath $tmpMap -FlashKb 128
    Check "镜像结束地址" ($img -and $img.End -eq 0x08000400) ("0x{0:X8}" -f $img.End)
    Check "flash 余量" ($img -and $img.Headroom -eq (128 * 1024 - 0x400)) ("$($img.Headroom) B")
} finally {
    Remove-Item $tmpMap -Force -ErrorAction SilentlyContinue
}

Write-Host ""
if ($fail -eq 0) {
    Write-Host "全部通过" -ForegroundColor Green
    exit 0
}
Write-Host "$fail 项失败" -ForegroundColor Red
exit 1
