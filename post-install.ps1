# post-install.ps1 —— gbOS86 已写入内置硬盘后运行（管理员 PowerShell）
# 做四件事：
#   1) 找到内置硬盘的 ESP（300MB）并临时挂载盘符；
#   2) 把 GRUB（grubx64.efi）与 acpi_override.cpio 放进 ESP:\EFI\gbos86\；
#      确保内核仍在 ESP:\EFI\gbos86\BOOTX64.EFI（若不对劲就换回真内核）；
#   3) 用 bcdedit 复制 {bootmgr} 创建固件启动项 "gbOS86 GRUB"（path=\EFI\gbos86\grubx64.efi）并置顶
#      —— GRUB 菜单：默认 gbOS86（带触控板/键盘修复），另有 verbose 与 Windows 11 项；
#   4) 还原 U 盘上的 gbos.cfg（取消 MODE=install），避免 U 盘下次开机又跑安装器。

$ErrorActionPreference = 'Stop'

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

$fixDir = 'D:\gbos-x86\fix'
$grubSrc = Join-Path $fixDir 'esp\grubx64.efi'
$cpioSrc = Join-Path $fixDir 'acpi_override.cpio'
$kernelFix = Join-Path $fixDir 'GBOSKRN.EFI'
foreach ($f in @($grubSrc, $cpioSrc, $kernelFix)) {
    if (-not (Test-Path -LiteralPath $f)) { Write-Host "缺少文件：$f"; exit 1 }
}

$letter = $null
try {
    # --- 确认内部安装存在 ---
    $sysVol = Get-Volume -FileSystemLabel 'GBOSSYS' -ErrorAction SilentlyContinue
    if (-not $sysVol) { Write-Host '错误：找不到卷标为 GBOSSYS 的分区——安装没有成功？请先完成第一步安装。'; exit 1 }
    $dataVol = Get-Volume -FileSystemLabel 'GBOS_DATA' -ErrorAction SilentlyContinue
    if ($dataVol) { Write-Host ("已找到内置安装：GBOSSYS {0:N1} GB，GBOS_DATA {1:N1} GB" -f ($sysVol.Size / 1GB), ($dataVol.Size / 1GB)) }
    else { Write-Host ("已找到内置安装：GBOSSYS {0:N1} GB，GBOS_DATA 卷未识别（可能正常，稍后看）" -f ($sysVol.Size / 1GB)) }

    # --- 找内置盘（非 USB）的 EFI 分区 ---
    $efiPart = $null
    $disk = $null
    foreach ($d in (Get-Disk | Where-Object { $_.BusType -ne 'USB' })) {
        $p = Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' } | Select-Object -First 1
        if ($p) { $disk = $d; $efiPart = $p; break }
    }
    if (-not $efiPart) { Write-Host '错误：找不到内置硬盘的 EFI 系统分区。'; exit 1 }
    Write-Host ("内置 ESP：Disk {0} p{1}（{2:N0} MB）" -f $disk.Number, $efiPart.PartitionNumber, ($efiPart.Size / 1MB))

    # --- 给 ESP 临时盘符（mountvol X: /s） ---
    foreach ($c in [char[]]'QRSTUVWXYZ') {
        if (-not (Test-Path "${c}:\")) { $letter = [string]$c; break }
    }
    if (-not $letter) { Write-Host '错误：没有空闲盘符。'; exit 1 }
    Write-Host "临时挂载 ESP 到 ${letter}: ..."
    $mo = (& mountvol.exe "${letter}:" /s 2>&1 | Out-String).Trim()
    if ($mo) { Write-Host ("  mountvol: " + $mo) }
    Start-Sleep -Milliseconds 800
    if (-not (Test-Path "${letter}:\EFI")) {
        Write-Host "错误：mountvol ${letter}: /s 后仍看不到 ${letter}:\EFI"; exit 1
    }

    $gdir = "${letter}:\EFI\gbos86"
    if (-not (Test-Path -LiteralPath $gdir)) { New-Item -ItemType Directory -Force -Path $gdir | Out-Null }

    Copy-Item -LiteralPath $grubSrc -Destination (Join-Path $gdir 'grubx64.efi') -Force
    Copy-Item -LiteralPath $cpioSrc -Destination (Join-Path $gdir 'acpi_override.cpio') -Force
    Write-Host '  已复制 grubx64.efi 与 acpi_override.cpio 到 EFI\gbos86\'

    $kDst = Join-Path $gdir 'BOOTX64.EFI'
    $needKernel = $true
    if (Test-Path -LiteralPath $kDst) {
        $len = (Get-Item -LiteralPath $kDst).Length
        if ($len -eq 33551360) { $needKernel = $false }
        else { Write-Host ("  BOOTX64.EFI 大小 {0} 不对（应在 33551360），将替换为真内核。" -f $len) }
    }
    if ($needKernel) { Copy-Item -LiteralPath $kernelFix -Destination $kDst -Force; Write-Host '  已放置内核 EFI\gbos86\BOOTX64.EFI' }
    else { Write-Host '  内核 EFI\gbos86\BOOTX64.EFI 已在（大小正确）' }

    Write-Host ''
    Write-Host '--- EFI\gbos86\ 清单 ---'
    Get-ChildItem -LiteralPath $gdir | Select-Object Name, Length | Format-Table -AutoSize | Out-String | Write-Host

    # --- 创建 UEFI 启动项（复制 {bootmgr}，改 path 为 grubx64.efi） ---
    $out = (& bcdedit.exe /copy '{bootmgr}' /d 'gbOS86 GRUB' 2>&1 | Out-String).Trim()
    Write-Host ('bcdedit /copy: ' + $out)
    if ($out -match '\{[0-9a-fA-F\-]{36}\}') {
        $guid = $Matches[0]
        Write-Host "新启动项 GUID: $guid"
        foreach ($el in @('locale','inherit','default','resumeobject','displayorder','toolsdisplayorder','timeout')) {
            & bcdedit.exe /deletevalue $guid $el 2>&1 | Out-Null
        }
        $o1 = (& bcdedit.exe /set $guid device "partition=${letter}:" 2>&1 | Out-String).Trim()
        Write-Host ('  set device: ' + $o1)
        $o2 = (& bcdedit.exe /set $guid path '\EFI\gbos86\grubx64.efi' 2>&1 | Out-String).Trim()
        Write-Host ('  set path:   ' + $o2)
        $o3 = (& bcdedit.exe /set '{fwbootmgr}' displayorder $guid /addfirst 2>&1 | Out-String).Trim()
        Write-Host ('  addfirst:   ' + $o3)
    } else {
        Write-Host '错误：bcdedit 没有返回新 GUID，启动项未创建。把上面输出发给我。'
    }

    # --- 卸载 ESP ---
    & mountvol.exe "${letter}:" /d 2>&1 | Out-Null
    Write-Host "已卸载 ${letter}:"

    # --- 还原 U 盘 gbos.cfg ---
    $bk = Join-Path $fixDir 'backup-install\gbos.cfg.before-install'
    $uVol = Get-Volume | Where-Object { $_.FileSystemLabel -eq 'GBOS' } | Select-Object -First 1
    if ((Test-Path -LiteralPath $bk) -and $uVol) {
        $target = $null
        if ($uVol.DriveLetter) { $target = "$($uVol.DriveLetter):\gbos\gbos.cfg" }
        else {
            $uid = $uVol.UniqueId
            if (-not $uid.EndsWith('\')) { $uid = $uid + '\' }
            $target = $uid + 'gbos\gbos.cfg'
        }
        try {
            if ($target.StartsWith('\\?\')) {
                if ([IO.File]::Exists($target)) { [IO.File]::SetAttributes($target, [IO.FileAttributes]::Normal) }
                [IO.File]::Copy($bk, $target, $true)
            } else {
                Copy-Item -LiteralPath $bk -Destination $target -Force
            }
            Write-Host "已还原 U 盘配置：$target"
        } catch {
            Write-Host "还原 U 盘配置失败（稍后手动处理）：$($_.Exception.Message)"
        }
    } else {
        Write-Host '未找到 U 盘 GBOS 卷或备份，跳过还原（请告诉我）。'
    }

    Write-Host ''
    Write-Host '完成。现在可以重启：将出现 GRUB 菜单，默认 8 秒进入 gbOS86（带触控板/键盘修复）；第三项是 Windows 11。'
    Write-Host '若 GRUB 没出现，开机按 F12 选 "gbOS86 GRUB" 或 "Windows Boot Manager"。'
    exit 0
} catch {
    Write-Host "错误：$($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    try { if ($letter) { & mountvol.exe "${letter}:" /d 2>&1 | Out-Null } } catch {}
    exit 1
}
