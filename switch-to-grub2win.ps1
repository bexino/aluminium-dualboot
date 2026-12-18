# switch-to-grub2win.ps1 —— 切换到 Grub2Win 菜单；gbOS86 自己的 GRUB 改为 0 秒直进（管理员 PowerShell）
# 做两件事：
#   1) 把内置 ESP 里的 EFI\gbos86\grubx64.efi 换成 0 秒直进版（旧文件备份为 grubx64.prev.efi）；
#   2) 把固件启动顺序的第一位改回 Windows Boot Manager —— 这台机器的 {bootmgr} 已被 Grub2Win 接管
#      （path = \efi\grub2win\g2bootmgr\gnugrub.kernel64.efi），所以第一位就是 Grub2Win 菜单。
# 不动 C:\grub2 的 Grub2Win 配置（那部分已经直接写好，见 usersection.cfg）。

$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

$newGrub = 'D:\gbos-x86\fix\esp\grubx64-0s.efi'
if (-not (Test-Path -LiteralPath $newGrub)) { Write-Host "缺少文件：$newGrub"; exit 1 }
if ((Get-Item -LiteralPath $newGrub).Length -ne 3600384) { Write-Host 'grubx64-0s.efi 大小异常。'; exit 1 }

$letter = $null
try {
    Write-Host '--- 当前 Grub2Win / Windows 启动管理器 ---'
    $bm = (& bcdedit.exe /enum '{bootmgr}' 2>&1 | Out-String)
    ($bm -split "`r?`n" | Where-Object { $_ -match 'path|description|device' }) | ForEach-Object { Write-Host ('  ' + $_.Trim()) }

    foreach ($c in [char[]]'QRSTUVWXYZ') { if (-not (Test-Path "${c}:\")) { $letter = [string]$c; break } }
    if (-not $letter) { Write-Host '错误：没有空闲盘符。'; exit 1 }
    Write-Host "临时挂载内置 ESP 到 ${letter}: ..."
    $mo = (& mountvol.exe "${letter}:" /s 2>&1 | Out-String).Trim()
    if ($mo) { Write-Host ("  mountvol: " + $mo) }
    Start-Sleep -Milliseconds 800
    if (-not (Test-Path "${letter}:\EFI")) { Write-Host "错误：${letter}: 看不到 EFI 目录。"; exit 1 }

    $gdir = "${letter}:\EFI\gbos86"
    if (-not (Test-Path -LiteralPath $gdir)) { Write-Host "错误：找不到 $gdir"; exit 1 }
    $dst = Join-Path $gdir 'grubx64.efi'
    if (Test-Path -LiteralPath $dst) {
        Copy-Item -LiteralPath $dst -Destination (Join-Path $gdir 'grubx64.prev.efi') -Force
        Write-Host '  已备份旧 grubx64.efi -> grubx64.prev.efi'
    }
    Copy-Item -LiteralPath $newGrub -Destination $dst -Force
    $len = (Get-Item -LiteralPath $dst).Length
    Write-Host ("  已写入 0 秒版 grubx64.efi（{0:N0} 字节）" -f $len)
    if ($len -ne 3600384) { Write-Host '错误：写入后大小不对。'; exit 1 }

    & mountvol.exe "${letter}:" /d 2>&1 | Out-Null
    Write-Host "已卸载 ${letter}:"

    Write-Host '--- 把 Grub2Win（Windows Boot Manager）放回固件启动顺序第一位 ---'
    $o = (& bcdedit.exe /set '{fwbootmgr}' displayorder '{bootmgr}' /addfirst 2>&1 | Out-String).Trim()
    Write-Host ('  ' + $o)
    Write-Host '--- 当前固件启动顺序 ---'
    $fw = (& bcdedit.exe /enum firmware 2>&1 | Out-String)
    $fwLines = $fw -split "`r?`n"
    $show = $false
    foreach ($l in $fwLines) {
        if ($l -match 'displayorder') { $show = $true }
        if ($show -and $l.Trim() -ne '') { Write-Host ('  ' + $l.Trim()) }
        if ($show -and $l -match '^timeout') { break }
    }

    Write-Host ''
    Write-Host '完成。重启后的顺序：'
    Write-Host '  Grub2Win 菜单（默认 Windows，超时 10 秒）-> 第 2 项 "gbOS86 (Googlebook OS)"（或按 g）'
    Write-Host '  -> gbOS86 的 GRUB（0 秒，无菜单，自动带 i8042 + ACPI 覆盖）-> 进入 Google Book OS。'
    Write-Host '若 Grub2Win 菜单没出现：开机 F12，选 Windows Boot Manager（Grub2Win）或 "gbOS86 GRUB"（直进系统）。'
    exit 0
} catch {
    Write-Host "错误：$($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    exit 1
} finally {
    if ($letter) { try { & mountvol.exe "${letter}:" /d 2>&1 | Out-Null } catch {} }
}
