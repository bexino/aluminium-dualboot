# install-usb-grub.ps1 —— 给 gbOS86 U 盘的 EFI 分区安装 GRUB 引导器（触控板 ACPI 覆盖 + 键盘参数）
# 需要管理员 PowerShell：
#   powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\install-usb-grub.ps1"
# 做三件事（只动 U 盘 p1 EFI 分区，不动 E: GBOS 分区的内容）：
#   1) 原 EFI\BOOT\BOOTX64.EFI（gbOS86 内核）另存为 EFI\BOOT\GBOSKRN.EFI
#   2) EFI\BOOT\BOOTX64.EFI 换成 GRUB standalone（菜单：修复项 / 原版）
#   3) 放入 EFI\BOOT\acpi_override.cpio（kernel/firmware/acpi/SSDT29.aml）
# 说明：不分配盘符，直接通过 \\?\Volume{GUID}\ 路径访问 ESP（上次 diskpart 分配盘符后挂载不可见）。

$ErrorActionPreference = 'Stop'

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

$fixDir = 'D:\gbos-x86\fix'
$grub   = Join-Path $fixDir 'bootx64.efi'
$cpio   = Join-Path $fixDir 'acpi_override.cpio'
foreach ($f in @($grub, $cpio)) {
    if (-not (Test-Path -LiteralPath $f)) { Write-Host "缺少文件：$f"; exit 1 }
}

try {
    $ePart = Get-Partition -DriveLetter E -ErrorAction Stop
    $diskNum = $ePart.DiskNumber
    $disk = Get-Disk -Number $diskNum -ErrorAction Stop
    if ($disk.BusType -ne 'USB') { Write-Host "错误：E: 不在 USB 磁盘上（BusType=$($disk.BusType)），中止。"; exit 1 }

    $efiPart = Get-Partition -DiskNumber $diskNum -ErrorAction Stop | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' } | Select-Object -First 1
    if (-not $efiPart) { Write-Host '错误：找不到 EFI 分区。'; exit 1 }

    Write-Host ("目标 U 盘：Disk {0} | {1} | {2:N1} GB" -f $diskNum, $disk.FriendlyName, ($disk.Size / 1GB))
    Write-Host ("EFI 分区：分区 {0}，{1:N0} MB，卷 GUID {2}" -f $efiPart.PartitionNumber, ($efiPart.Size / 1MB), $efiPart.Guid)

    $vol = "\\?\Volume$($efiPart.Guid)\"
    $bootDir = $vol + 'EFI\BOOT'
    $boot = $vol + 'EFI\BOOT\BOOTX64.EFI'
    $kern = $vol + 'EFI\BOOT\GBOSKRN.EFI'
    $cpioDst = $vol + 'EFI\BOOT\acpi_override.cpio'

    if (-not [System.IO.Directory]::Exists($bootDir)) {
        Write-Host "错误：EFI 分区里找不到 EFI\BOOT（已尝试卷路径 $vol）"
        Write-Host '--- 该卷根目录内容 ---'
        try { foreach ($e in [System.IO.Directory]::GetFileSystemEntries($vol)) { Write-Host "  $e" } } catch { Write-Host "列目录失败: $($_.Exception.Message)" }
        exit 1
    }

    if (-not [System.IO.File]::Exists($boot)) {
        Write-Host '错误：EFI\BOOT\BOOTX64.EFI 不存在。'
        exit 1
    }
    $bootLen = ([System.IO.FileInfo]$boot).Length
    Write-Host ("现有 BOOTX64.EFI：{0:N0} 字节" -f $bootLen)

    if ([System.IO.File]::Exists($kern)) {
        Write-Host 'GBOSKRN.EFI 已存在（原内核已备份过），跳过另存。'
    } else {
        [System.IO.File]::Copy($boot, $kern)
        Write-Host '已把原内核另存为 EFI\BOOT\GBOSKRN.EFI'
    }

    if ([System.IO.File]::Exists($boot)) { [System.IO.File]::SetAttributes($boot, [System.IO.FileAttributes]::Normal) }
    if ([System.IO.File]::Exists($cpioDst)) { [System.IO.File]::SetAttributes($cpioDst, [System.IO.FileAttributes]::Normal) }
    [System.IO.File]::Copy($grub, $boot, $true)
    [System.IO.File]::Copy($cpio, $cpioDst, $true)
    Write-Host '已写入 GRUB (BOOTX64.EFI) 与 acpi_override.cpio'

    Write-Host '--- EFI\BOOT 文件清单 ---'
    foreach ($f in [System.IO.Directory]::GetFiles($bootDir)) {
        $fi = [System.IO.FileInfo]$f
        Write-Host ("  {0,-24} {1,12:N0} 字节" -f $fi.Name, $fi.Length)
    }

    Write-Host '完成。重启按 F12 → 选 U 盘 (UEFI) → GRUB 菜单（默认 5 秒进修复项）→ gbOS86 菜单按 1+回车（或等 15 秒）。'
    exit 0
} catch {
    Write-Host "错误：$($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    exit 1
}
