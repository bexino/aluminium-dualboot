# prep-update.ps1 —— 补全安装器 Update 分支的前置条件（管理员 PowerShell）
# 背景：上一次安装已把 p5 GBOSSYS(12G, FAT32) 与 p6 GBOS_DATA 建好并格式化，但热改分区表后
# 块设备节点失效，安装器在“挂载内置 ESP”时挂掉。重启后设备正常；重新进安装器选 1) Update 即可接着装，
# 但 Update 分支要求：
#   1) 内置 ESP 里已有 EFI\gbos86\BOOTX64.EFI（内核）—— 否则它报 "not a gbOS86 EFI partition"；
#   2) 我们的双启动布局没有物理 GBOS_META 分区，/metadata 使用 GBOSSYS\gbos\metadata.img（64MB ext4）——
#      Update 分支不会自动创建它（只有首次安装分支才建），所以这里先放好。
# 本脚本只写这两样 + 建 gbos/logs 目录，不动 Windows 引导、不动现有分区。

$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

$fixDir = 'D:\gbos-x86\fix'
$kernel = Join-Path $fixDir 'GBOSKRN.EFI'
$meta   = Join-Path $fixDir 'metadata.img'
foreach ($f in @($kernel, $meta)) { if (-not (Test-Path -LiteralPath $f)) { Write-Host "缺少文件：$f"; exit 1 } }
if ((Get-Item -LiteralPath $kernel).Length -ne 33551360) { Write-Host "内核大小异常。"; exit 1 }
if ((Get-Item -LiteralPath $meta).Length -ne 67108864) { Write-Host "metadata.img 大小异常。"; exit 1 }

function Free-Letter {
    foreach ($c in [char[]]'QRSTUVWXYZ') { if (-not (Test-Path "${c}:\")) { return [string]$c } }
    return $null
}

$espL = $null; $sysL = $null
try {
    # 1) 确认内部两个分区在
    $sysVol = Get-Volume -FileSystemLabel 'GBOSSYS' -ErrorAction SilentlyContinue
    $dataVol = Get-Volume -FileSystemLabel 'GBOS_DATA' -ErrorAction SilentlyContinue
    if (-not $sysVol) { Write-Host '错误：找不到内部 GBOSSYS 卷。安装分区状态不对？'; exit 1 }
    Write-Host ("找到内置安装分区：GBOSSYS {0:N2} GB（盘符 '{1}'），GBOS_DATA {2}" -f ($sysVol.Size/1GB), $sysVol.DriveLetter, $(if($dataVol){"{0:N2} GB" -f ($dataVol.Size/1GB)}else{"未找到"}))
    if (-not $dataVol) { Write-Host '警告：GBOS_DATA 卷没识别到，继续。' }

    # 2) 找内置盘的 ESP 并挂临时盘符（mountvol <letter>: /s 挂的是本机系统 ESP = 内置盘 EFI）
    $espL = Free-Letter
    if (-not $espL) { Write-Host '错误：无空闲盘符。'; exit 1 }
    Write-Host "挂载内置 ESP 到 ${espL}: ..."
    $o = (& mountvol.exe "${espL}:" /s 2>&1 | Out-String).Trim()
    if ($o) { Write-Host ("  mountvol: " + $o) }
    Start-Sleep -Milliseconds 800
    if (-not (Test-Path "${espL}:\EFI")) { Write-Host "错误：${espL}: 看不到 EFI 目录，mountvol /s 失败。停止。"; exit 1 }

    $gdir = "${espL}:\EFI\gbos86"
    if (-not (Test-Path -LiteralPath $gdir)) { New-Item -ItemType Directory -Force -Path $gdir | Out-Null }
    $kdst = Join-Path $gdir 'BOOTX64.EFI'
    Copy-Item -LiteralPath $kernel -Destination $kdst -Force
    $klen = (Get-Item -LiteralPath $kdst).Length
    Write-Host ("  [1/2] 内核已写入 ESP:\EFI\gbos86\BOOTX64.EFI（{0:N0} 字节）" -f $klen)
    if ($klen -ne 33551360) { Write-Host '错误：写入后大小不对。'; exit 1 }

    # 3) 在 GBOSSYS 里放 metadata.img 并建 logs
    if ($sysVol.DriveLetter) {
        $sysRoot = "$($sysVol.DriveLetter):\"
    } else {
        $sysL = Free-Letter
        if (-not $sysL) { Write-Host '错误：无空闲盘符挂 GBOSSYS。'; exit 1 }
        Write-Host "挂载 GBOSSYS 到 ${sysL}: ..."
        $volPath = $sysVol.UniqueId
        if (-not $volPath.EndsWith('\')) { $volPath += '\' }
        $o2 = (& mountvol.exe "${sysL}:" $volPath 2>&1 | Out-String).Trim()
        if ($o2) { Write-Host ("  mountvol: " + $o2) }
        Start-Sleep -Milliseconds 800
        if (-not (Test-Path "${sysL}:\")) { Write-Host '错误：GBOSSYS 挂载失败。'; exit 1 }
        $sysRoot = "${sysL}:\"
    }
    $gSys = Join-Path $sysRoot 'gbos'
    if (-not (Test-Path -LiteralPath $gSys)) { New-Item -ItemType Directory -Force -Path $gSys | Out-Null }
    if (-not (Test-Path -LiteralPath (Join-Path $gSys 'logs'))) { New-Item -ItemType Directory -Force -Path (Join-Path $gSys 'logs') | Out-Null }
    Copy-Item -LiteralPath $meta -Destination (Join-Path $gSys 'metadata.img') -Force
    $mlen = (Get-Item -LiteralPath (Join-Path $gSys 'metadata.img')).Length
    Write-Host ("  [2/2] 已写入 GBOSSYS:\gbos\metadata.img（{0:N0} 字节）" -f $mlen)
    if ($mlen -ne 67108864) { Write-Host '错误：metadata.img 写入大小不对。'; exit 1 }

    Write-Host ''
    Write-Host 'GBOSSYS 现有内容：'
    Get-ChildItem -LiteralPath $gSys | Select-Object Name, Length | Format-Table -AutoSize | Out-String | Write-Host

    Write-Host '完成。接下来：'
    Write-Host '  1) 保持 U 盘插着，重启 -> F12 -> U 盘 (UEFI)。GRUB 5 秒后自动进安装器。'
    Write-Host '  2) 安装器会显示 "Found an existing gbOS86 install..."，在 choice> 输入 1 回车（Update it，保留数据）。'
    Write-Host '  3) 这次它会顺利复制（约 5~15 分钟）-> 看到 "Update done. Remove the USB stick and turn the laptop back on." 按回车关机。'
    Write-Host '  4) 拔掉 U 盘，开机进 Windows，然后运行 post-install.ps1。'
    exit 0
} catch {
    Write-Host "错误：$($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    exit 1
} finally {
    if ($espL) { try { & mountvol.exe "${espL}:" /d 2>&1 | Out-Null } catch {} }
    if ($sysL) { try { & mountvol.exe "${sysL}:" /d 2>&1 | Out-Null } catch {} }
}
