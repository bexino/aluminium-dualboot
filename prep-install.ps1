# prep-install.ps1 —— 安装到内置硬盘前的准备（在管理员 PowerShell 里运行）
# 做两件事：
#   1) 在 U 盘 EFI 分区（p1）放好真正的 gbOS86 内核 EFI/gbos86/BOOTX64.EFI（安装器 KERNEL 首选路径），
#      并把 EFI/BOOT/BOOTX64.EFI 换成带 gbos_install_confirm=yes 的 GRUB（默认 5 秒自动进入）。
#   2) 备份并修改 E:\gbos\gbos.cfg：MODE=install、GBOS_INSTALL_MODE=dualboot、INSTALL_DISK=nvme0n1
#      —— 下次从 U 盘启动就会无人值守地把系统装到内置硬盘 150GB 空闲区（双启动、不擦任何现有分区）。

$ErrorActionPreference = 'Stop'

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

$fixDir = 'D:\gbos-x86\fix'
$newGrub = Join-Path $fixDir 'esp\usb-bootx64-install.efi'
$kernelSrc = 'E:\EFI\BOOT\BOOTX64.EFI'
foreach ($f in @($newGrub, $kernelSrc)) {
    if (-not (Test-Path -LiteralPath $f)) { Write-Host "缺少文件：$f"; exit 1 }
}
$kernelLen = (Get-Item -LiteralPath $kernelSrc).Length
if ($kernelLen -ne 33551360) { Write-Host "警告：$kernelSrc 大小 $kernelLen 不是 33551360（疑似不是原版内核）。中止。"; exit 1 }

try {
    $ePart = Get-Partition -DriveLetter E -ErrorAction Stop
    $diskNum = $ePart.DiskNumber
    $disk = Get-Disk -Number $diskNum -ErrorAction Stop
    if ($disk.BusType -ne 'USB') { Write-Host "错误：E: 不在 USB 磁盘上（BusType=$($disk.BusType)）。"; exit 1 }

    $efiPart = Get-Partition -DiskNumber $diskNum -ErrorAction Stop | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' } | Select-Object -First 1
    if (-not $efiPart) { Write-Host '错误：U 盘上找不到 EFI 分区。'; exit 1 }
    $vol = "\\?\Volume$($efiPart.Guid)\"
    Write-Host ("U 盘 Disk {0}，EFI 分区 p{1}，卷 {2}" -f $diskNum, $efiPart.PartitionNumber, $efiPart.Guid)

    # 1) 写 U 盘 p1
    $dirGbos86 = $vol + 'EFI\gbos86'
    if (-not [IO.Directory]::Exists($dirGbos86)) { [void][IO.Directory]::CreateDirectory($dirGbos86) }

    $dstKernel = $dirGbos86 + '\BOOTX64.EFI'
    if ([IO.File]::Exists($dstKernel)) { [IO.File]::SetAttributes($dstKernel, [IO.FileAttributes]::Normal) }
    [IO.File]::Copy($kernelSrc, $dstKernel, $true)
    $fs = [IO.File]::OpenRead($dstKernel); $klen = $fs.Length; $fs.Close()
    Write-Host ("  [1/2] 内核 -> EFI\gbos86\BOOTX64.EFI  ({0:N0} 字节)" -f $klen)

    $dstBoot = $vol + 'EFI\BOOT\BOOTX64.EFI'
    if ([IO.File]::Exists($dstBoot)) { [IO.File]::SetAttributes($dstBoot, [IO.FileAttributes]::Normal) }
    [IO.File]::Copy($newGrub, $dstBoot, $true)
    $fs = [IO.File]::OpenRead($dstBoot); $glen = $fs.Length; $fs.Close()
    Write-Host ("  [2/2] GRUB（带自动确认安装参数）-> EFI\BOOT\BOOTX64.EFI  ({0:N0} 字节)" -f $glen)
    if ($glen -ne 3600384) { Write-Host "警告：GRUB 大小 $glen 不是 3600384，请检查。" }

    # 2) 修改 E:\gbos\gbos.cfg（先备份原文件）
    $cfg = 'E:\gbos\gbos.cfg'
    $bkDir = Join-Path $fixDir 'backup-install'
    New-Item -ItemType Directory -Force -Path $bkDir | Out-Null
    $bk = Join-Path $bkDir 'gbos.cfg.before-install'
    Copy-Item -LiteralPath $cfg -Destination $bk -Force
    Write-Host "  已备份 gbos.cfg -> $bk"

    $text = [IO.File]::ReadAllText($cfg)
    if ($text -notmatch '(?m)^MODE=ask[ \t]*$') { Write-Host '错误：gbos.cfg 里找不到 MODE=ask 行，中止。'; exit 1 }
    $text = [regex]::Replace($text, '(?m)^MODE=ask[ \t]*$', 'MODE=install')
    $keys = @('GBOS_INSTALL_MODE=dualboot', 'INSTALL_DISK=nvme0n1')
    foreach ($kv in $keys) {
        $k = $kv.Split('=')[0]
        if ($text -notmatch ('(?m)^' + [regex]::Escape($k) + '=')) { $text = $text.TrimEnd() + "`n" + $kv + "`n" }
    }
    [IO.File]::WriteAllBytes($cfg, [Text.Encoding]::UTF8.GetBytes($text))
    Write-Host '  已写入安装模式：MODE=install / GBOS_INSTALL_MODE=dualboot / INSTALL_DISK=nvme0n1'

    Write-Host ''
    Write-Host '准备完成。接下来：'
    Write-Host '  1) 重启，F12 -> 选 U 盘 (UEFI)。GRUB 5 秒后自动进安装模式（无需按键）。'
    Write-Host '  2) 屏幕出现安装器（Target Disk: /dev/nvme0n1）后，它会自动分区、复制、校验（约 5~15 分钟）。'
    Write-Host '  3) 看到 "gbOS86 is successfully installed on /dev/nvme0n1 alongside existing OS!" 后按 2 关机（或等它重启后拔掉 U 盘）。'
    Write-Host '  4) 先开机进 Windows，再运行 post-install.ps1。'
    exit 0
} catch {
    Write-Host "错误：$($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    exit 1
}
