# write-usb.ps1 —— 把 gbOS86 镜像整盘写入 U 盘（Disk 1）
# 必须以管理员身份运行。会清除 U 盘上的所有数据（原 Ventoy 环境）。
# 用法（管理员 PowerShell）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\write-usb.ps1"
# 变更：写完立即回读校验，绝不 rescan/挂载（避免 Windows 自动挂载 FAT32 改写字节导致哈希不符）。失败时打印首个不一致偏移。

$ErrorActionPreference = 'Stop'

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

$img         = 'D:\gbos-x86\dist\gbOS86-20261217.img'
$expectedSha = 'ae442466112a09e735615b146f7233d263a800d0a51a0a8d1e53cd5f391b84f2'
$diskNum     = 1

if (-not (Test-Path -LiteralPath $img)) { Write-Host "找不到镜像：$img"; exit 1 }
$srcLen = (Get-Item -LiteralPath $img).Length
$imgSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $img).Hash.ToLower()
if ($imgSha -ne $expectedSha) { Write-Host "D 盘镜像本身哈希不对：$imgSha（先别写盘，告知助手）"; exit 1 }

$disk = Get-Disk -Number $diskNum
Write-Host ("目标磁盘：Disk {0} | {1} | {2} | {3:N1} GB | {4}" -f $disk.Number, $disk.FriendlyName, $disk.BusType, ($disk.Size / 1GB), $disk.PartitionStyle)
if ($disk.BusType -ne 'USB') { Write-Host '错误：Disk 1 不是 USB 磁盘，中止。'; exit 1 }
if ($srcLen -gt $disk.Size) { Write-Host '错误：镜像比 U 盘大。'; exit 1 }

Write-Host ''
Write-Host '!!! 即将清除此 U 盘上的所有数据（Ventoy 与三个 ISO 已备份到 D:\usb-backup）。 !!!'
$ans = Read-Host '输入 YES 确认继续'
if ($ans -ne 'YES') { Write-Host '已取消。'; exit 1 }

# 1) 清盘（不再 rescan，直到写完校验完成）
Write-Host '[1/3] 清除分区表...'
try {
    Clear-Disk -Number $diskNum -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop
} catch {
    Write-Host "Clear-Disk 失败：$($_.Exception.Message)，改用 diskpart clean..."
    $tmp = [IO.Path]::GetTempFileName()
    Set-Content -LiteralPath $tmp -Value "select disk $diskNum`r`nclean" -Encoding ASCII
    & diskpart.exe /s $tmp | Out-Null
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Seconds 2

# 2) 写原始镜像
Write-Host ("[2/3] 写入镜像（{0:N2} GB）到 \\.\PhysicalDrive{1} ..." -f ($srcLen / 1GB), $diskNum)
$fs  = [System.IO.File]::Open('\\.\PhysicalDrive' + $diskNum, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
try {
    $src = [System.IO.File]::OpenRead($img)
    try {
        $buf      = New-Object byte[] (4 * 1024 * 1024)
        $written  = [long]0
        $lastPct  = -1
        while ($true) {
            $n = $src.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $fs.Write($buf, 0, $n)
            $written += $n
            $pct = [int](100 * $written / $srcLen)
            if ($pct -ne $lastPct) {
                $lastPct = $pct
                Write-Host ("  写入 {0:N1}%  ({1:N2} / {2:N2} GB)" -f $pct, ($written / 1GB), ($srcLen / 1GB))
            }
        }
        $fs.Flush($true)
        Write-Host ("  已写入 {0:N0} 字节" -f $written)
    } finally { $src.Close() }
} finally { $fs.Close() }

# 3) 立即回读校验（不 rescan、不挂载，避免 Windows 改动 FAT32）
Write-Host '[3/3] 回读校验 SHA256（不挂载分区）...'
$fs = [System.IO.File]::Open('\\.\PhysicalDrive' + $diskNum, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
try {
    $sha     = [System.Security.Cryptography.SHA256]::Create()
    $buf     = New-Object byte[] (4 * 1024 * 1024)
    $hashed  = [long]0
    $lastPct = -1
    while ($hashed -lt $srcLen) {
        $want = [int][Math]::Min([long]$buf.Length, ($srcLen - $hashed))
        $n    = $fs.Read($buf, 0, $want)
        if ($n -le 0) { break }
        [void]$sha.TransformBlock($buf, 0, $n, $null, 0)
        $hashed += $n
        $pct = [int](100 * $hashed / $srcLen)
        if ($pct -ne $lastPct) {
            $lastPct = $pct
            Write-Host ("  校验 {0:N1}%  ({1:N2} / {2:N2} GB)" -f $pct, ($hashed / 1GB), ($srcLen / 1GB))
        }
    }
    [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
    $actual = -join ($sha.Hash | ForEach-Object { $_.ToString('x2') })
    Write-Host "期望 SHA256: $expectedSha"
    Write-Host "实际 SHA256: $actual"
    if ($actual -eq $expectedSha) {
        Write-Host '>>> 校验通过：U 盘已可启动 gbOS86'
        try { Set-Disk -Number $diskNum -IsOffline $true } catch {}
        Write-Host '>>> 已把 U 盘设为脱机（防止 Windows 挂载改写）。现在请立即重启：F12 → 选 U 盘（UEFI）。'
        exit 0
    } else {
        Write-Host '>>> 校验失败。下面比较物理盘与镜像，找第一个不一致的偏移...'
    }
} finally { $fs.Close() }

# 4) 失败诊断：找首个不一致偏移
$fs2 = [System.IO.File]::Open('\\.\PhysicalDrive' + $diskNum, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
$is2 = [System.IO.File]::OpenRead($img)
try {
    $b1 = New-Object byte[] (1024 * 1024); $b2 = New-Object byte[] (1024 * 1024)
    $off = [long]0; $found = -1
    while ($off -lt $srcLen) {
        $n1 = $fs2.Read($b1, 0, [int][Math]::Min([long]$b1.Length, $srcLen - $off))
        $n2 = $is2.Read($b2, 0, [int][Math]::Min([long]$b2.Length, $srcLen - $off))
        if ($n1 -ne $n2) { Write-Host ("读取长度不一致 @ {0}: disk={1} img={2}" -f $off, $n1, $n2); $found = $off; break }
        if ($n1 -le 0) { break }
        for ($i = 0; $i -lt $n1; $i++) {
            if ($b1[$i] -ne $b2[$i]) { $found = $off + $i; break }
        }
        if ($found -ge 0) { break }
        $off += $n1
    }
    if ($found -lt 0) { Write-Host '奇怪：逐字节比较未找到差异（可能是读取或哈希问题）。' }
    else {
        Write-Host ("首个不一致偏移: {0} (0x{0:X})  扇区 {1}" -f $found, [math]::Floor($found / 512))
        Write-Host ("U盘该处:  {0}" -f ([BitConverter]::ToString($b1, [int]($found % $b1.Length), 16)))
        Write-Host ("镜像该处: {0}" -f ([BitConverter]::ToString($b2, [int]($found % $b2.Length), 16)))
    }
} finally { $fs2.Close(); $is2.Close() }

Write-Host '不要重启。把以上输出发给助手。'
exit 2
