#Requires -Version 5.1
<#
.SYNOPSIS
    gbOS86 双系统一键安装工具（HONOR MagicBook 14 2026）

.DESCRIPTION
    把原先 5 个散装脚本合并为一个入口，并自动识别当前进度。
    只做一件事：让你少记步骤。

    命令：
      （不带参数）  打开交互菜单 —— 最省事，推荐
      auto      一键全自动：按阶段推进，只在中途必须重启时停下，重启后自动续跑
      status    体检 + 告诉你下一步该干什么
      build     在 WSL 里构建 gbOS86 镜像
      flash     整盘写 U 盘 + 部署触控板修复引导
      prep      准备安装（自动区分「首次安装」与「续装」）
      finish    安装收尾（ESP 引导文件 + 启动项 + 还原 U 盘配置）
      menu      切换 Grub2Win 菜单（gbOS86 侧 0 秒直进）
      backup    备份 ESP 与 BCD
      restore   从备份恢复 ESP 与 BCD
      help      显示帮助

.EXAMPLE
    .\gbos86.ps1              # 交互菜单
    .\gbos86.ps1 auto         # 一键全自动（管理员）
    .\gbos86.ps1 status       # 只看状态
    .\gbos86.ps1 flash -UsbDisk 1

.NOTES
    除 status / help / build 外都需要管理员权限。
    所有路径默认自动探测，可用参数覆盖。
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = '',

    # 目标 U 盘（Get-Disk 里的编号）。0 = 自动挑唯一的 USB 磁盘
    [int]$UsbDisk = 0,

    # 要写入的镜像；默认取构建目录 dist 下最新、最大的 .img
    [string]$Image,

    # 构建树目录（含 usb/ build.sh dist/）；默认自动探测
    [string]$BuildDir,

    # 杂项文件目录（GBOSKRN.EFI / esp\*.efi / acpi_override.cpio / metadata.img）
    [string]$FixDir,

    # WSL 发行版名
    [string]$Wsl = 'Debian',

    # 安装目标盘的内核设备名，默认按磁盘类型推断（nvme0n1 / sda）
    [string]$InstallDisk,

    # 跳过耗时校验
    [switch]$SkipVerify,

    # 跳过交互确认
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$OutputEncoding = [Text.Encoding]::UTF8
$Script:Root = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$Script:EfiType = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
$Script:KernelSize = 33551360
$Script:Grub8sSize = 3600384
$Script:MetaSize = 67108864

# ============================================================
#  输出辅助
# ============================================================
function Write-Head([string]$t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Write-Sub([string]$t)  { Write-Host "  $t" }
function Write-Ok([string]$t)   { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Write-Info([string]$t) { Write-Host "  [..]   $t" }
function Write-Warn2([string]$t){ Write-Host "  [!!]   $t" -ForegroundColor Yellow }
function Write-Bad([string]$t)  { Write-Host "  [XX]   $t" -ForegroundColor Red }
function Write-Next([string]$t) { Write-Host "  -> $t" -ForegroundColor Magenta }

function Fail([string]$msg) {
    Write-Bad $msg
    exit 1
}

function Test-Admin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Admin {
    if (-not (Test-Admin)) { Fail '需要管理员权限。请右键 PowerShell -> 以管理员身份运行，再执行本命令。' }
}

function Confirm-Action([string]$msg) {
    if ($Yes) { return }
    $ans = Read-Host "  $msg 输入 YES 继续"
    if ($ans -ne 'YES') { Write-Host '  已取消。'; exit 1 }
}

# ============================================================
#  探测
# ============================================================
function Resolve-FixDir {
    $cands = @()
    if ($FixDir) { $cands += $FixDir }
    $cands += (Join-Path $Script:Root 'fix')
    $cands += (Join-Path $Script:Root 'gbos-x86\fix')
    $cands += 'D:\gbos-x86\fix'
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'GBOSKRN.EFI'))) { return (Resolve-Path -LiteralPath $c).Path }
    }
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'esp'))) { return (Resolve-Path -LiteralPath $c).Path }
    }
    return $null
}

function Resolve-BuildDir {
    $cands = @()
    if ($BuildDir) { $cands += $BuildDir }
    $cands += (Join-Path $Script:Root 'gbos-x86')
    $cands += 'D:\gbos-x86'
    $cands += $Script:Root
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'build.sh'))) { return (Resolve-Path -LiteralPath $c).Path }
    }
    return $null
}

function Find-FreeLetter {
    foreach ($c in [char[]]'QRSTUVWXYZ') { if (-not (Test-Path "${c}:\")) { return [string]$c } }
    return $null
}

function Get-VolByLabel([string]$label) {
    return Get-Volume -FileSystemLabel $label -ErrorAction SilentlyContinue | Select-Object -First 1
}

function Get-InternalDisk {
    $d = Get-Disk | Where-Object { $_.BusType -ne 'USB' -and $_.IsBoot } | Select-Object -First 1
    if (-not $d) { $d = Get-Disk | Where-Object { $_.BusType -ne 'USB' } | Select-Object -First 1 }
    return $d
}

function Get-InternalEsp {
    $disk = Get-InternalDisk
    if (-not $disk) { return $null }
    $p = Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue |
        Where-Object { $_.GptType -eq $Script:EfiType } | Select-Object -First 1
    if (-not $p) { return $null }
    return [pscustomobject]@{ Disk = $disk; Partition = $p; Guid = $p.Guid }
}

function Get-UsbDisk {
    if ($UsbDisk -gt 0) {
        $d = Get-Disk -Number $UsbDisk -ErrorAction SilentlyContinue
        if (-not $d) { Fail "找不到 Disk $UsbDisk。先运行 Get-Disk 核对。" }
        if ($d.BusType -ne 'USB') { Fail "Disk $UsbDisk 不是 USB 设备（BusType=$($d.BusType)）。" }
        return $d
    }
    $usbs = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
    if ($usbs.Count -eq 0) { Fail '没有检测到 U 盘，请插好再试（或用 -UsbDisk 指定编号）。' }
    if ($usbs.Count -gt 1) {
        Write-Bad '检测到多个 USB 磁盘，请用 -UsbDisk 指定：'
        $usbs | ForEach-Object { Write-Sub ("Disk {0}  {1}  {2:N1} GB" -f $_.Number, $_.FriendlyName, ($_.Size / 1GB)) }
        exit 1
    }
    return $usbs[0]
}

function Get-UsbEspVolume([object]$usbDisk) {
    $p = Get-Partition -DiskNumber $usbDisk.Number -ErrorAction SilentlyContinue |
        Where-Object { $_.GptType -eq $Script:EfiType } | Select-Object -First 1
    if (-not $p) { return $null }
    return [pscustomobject]@{ Partition = $p; Root = "\\?\Volume$($p.Guid)\" }
}

function Mount-EspLetter {
    $esp = Get-InternalEsp
    if (-not $esp) { Fail '找不到内置硬盘的 EFI 系统分区。' }
    $letter = Find-FreeLetter
    if (-not $letter) { Fail '没有空闲盘符可挂载 ESP。' }
    $out = (& mountvol.exe "${letter}:" /s 2>&1 | Out-String).Trim()
    if ($out) { Write-Info ("mountvol: " + $out) }
    Start-Sleep -Milliseconds 800
    if (-not (Test-Path "${letter}:\EFI")) {
        try { & mountvol.exe "${letter}:" /d 2>&1 | Out-Null } catch { }
        Fail "挂载 ESP 到 ${letter}: 失败（看不到 EFI 目录）。"
    }
    Write-Ok "ESP 已挂载到 ${letter}:"
    return $letter
}

function Dismount-EspLetter([string]$letter) {
    if ($letter) { try { & mountvol.exe "${letter}:" /d 2>&1 | Out-Null } catch { } }
}

function Copy-ToEsp([string]$src, [string]$dst) {
    if ([IO.File]::Exists($dst)) { [IO.File]::SetAttributes($dst, [IO.FileAttributes]::Normal) }
    [IO.File]::Copy($src, $dst, $true)
}

function Get-FileLen([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return -1 }
    return (Get-Item -LiteralPath $p).Length
}

# 展示某个 ESP 产物状态；$want = -1 表示只要求存在
function Show-Artifact([string]$label, [long]$len, [long]$want) {
    $msg = "$label"
    if ($len -lt 0) {
        Write-Host ("  {0}  [缺] " -f $msg) -ForegroundColor Yellow -NoNewline
        Write-Host '不存在'
        return
    }
    if ($want -lt 0 -or $len -eq $want) {
        Write-Host ("  {0}  [OK] " -f $msg) -ForegroundColor Green -NoNewline
        Write-Host ("{0:N0} 字节" -f $len)
    } else {
        Write-Host ("  {0}  [!!] " -f $msg) -ForegroundColor Yellow -NoNewline
        Write-Host ("{0:N0} 字节（期望 {1:N0}）" -f $len, $want)
    }
}

function Resolve-KernelFile {
    $fx = Resolve-FixDir
    if ($fx) {
        $k = Join-Path $fx 'GBOSKRN.EFI'
        if ((Get-FileLen $k) -eq $Script:KernelSize) { return $k }
    }
    $usb = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
    if ($usb.Count -eq 1) {
        $ev = Get-UsbEspVolume $usb[0]
        if ($ev) {
            foreach ($rel in @('EFI\BOOT\GBOSKRN.EFI', 'EFI\BOOT\BOOTX64.EFI', 'EFI\gbos86\BOOTX64.EFI')) {
                $c = $ev.Root + $rel
                if ((Get-FileLen $c) -eq $Script:KernelSize) { return $c }
            }
        }
    }
    return $null
}

function Resolve-Artifact([string]$name) {
    $fx = Resolve-FixDir
    if (-not $fx) { return $null }
    $p = Join-Path $fx $name
    if (Test-Path -LiteralPath $p) { return $p }
    return $null
}

# ============================================================
#  U 盘 gbos.cfg 读写
# ============================================================
function Get-UsbGbosCfg {
    $v = Get-VolByLabel 'GBOS'
    if (-not $v) { return $null }
    if ($v.DriveLetter) { return "$($v.DriveLetter):\gbos\gbos.cfg" }
    $uid = $v.UniqueId
    if (-not $uid.EndsWith('\')) { $uid += '\' }
    return $uid + 'gbos\gbos.cfg'
}

function Set-UsbGbosMode([string]$mode) {
    $cfg = Get-UsbGbosCfg
    if (-not $cfg) { Write-Warn2 '未找到 U 盘的 GBOS 卷，跳过 gbos.cfg 修改。'; return $false }
    if (-not (Test-Path -LiteralPath $cfg)) { Write-Warn2 "找不到 $cfg"; return $false }
    $text = [IO.File]::ReadAllText($cfg)
    if ($text -match '(?m)^MODE=\w+[ \t]*$') {
        $text = [regex]::Replace($text, '(?m)^MODE=\w+[ \t]*$', "MODE=$mode")
    } else {
        $text = "MODE=$mode`n" + $text
    }
    [IO.File]::WriteAllBytes($cfg, [Text.Encoding]::UTF8.GetBytes($text))
    Write-Ok "U 盘 gbos.cfg -> MODE=$mode"
    return $true
}

function Add-UsbGbosKeys([string[]]$pairs) {
    $cfg = Get-UsbGbosCfg
    if (-not $cfg -or -not (Test-Path -LiteralPath $cfg)) { return }
    $text = [IO.File]::ReadAllText($cfg)
    foreach ($kv in $pairs) {
        $k = $kv.Split('=')[0]
        if ($text -match ('(?m)^' + [regex]::Escape($k) + '=')) {
            $text = [regex]::Replace($text, ('(?m)^' + [regex]::Escape($k) + '=.*$'), $kv)
        } else {
            $text = $text.TrimEnd() + "`n" + $kv + "`n"
        }
    }
    [IO.File]::WriteAllBytes($cfg, [Text.Encoding]::UTF8.GetBytes($text))
}

# ============================================================
#  阶段判定（全部从实际磁盘状态推导，不用状态文件）
# ============================================================
function Get-StageInfo {
    $info = [ordered]@{
        Gbossys      = $null
        GbosData     = $null
        Esp          = $null
        EspKernel    = -1
        EspGrub      = -1
        EspCpio      = -1
        BootmgrPath  = ''
        Grub2WinDir  = $null
        Usb          = @()
        Stage        = 0
        StageName    = ''
        Next         = ''
        NextWhy      = ''
    }

    $info.Gbossys = Get-VolByLabel 'GBOSSYS'
    $info.GbosData = Get-VolByLabel 'GBOS_DATA'
    $esp = Get-InternalEsp
    if ($esp) {
        $info.Esp = $esp
        $root = "\\?\Volume$($esp.Guid)\EFI\gbos86\"
        $info.EspKernel = Get-FileLen ($root + 'BOOTX64.EFI')
        $info.EspGrub = Get-FileLen ($root + 'grubx64.efi')
        $info.EspCpio = Get-FileLen ($root + 'acpi_override.cpio')
    }

    $bm = ''
    if (Test-Admin) { $bm = (& bcdedit.exe /enum '{bootmgr}' 2>&1 | Out-String) }
    foreach ($l in ($bm -split "`r?`n")) {
        if ($l -match '^\s*path\s+(.+)$') { $info.BootmgrPath = $Matches[1].Trim(); break }
    }
    if (Test-Path 'C:\grub2') { $info.Grub2WinDir = 'C:\grub2' }
    $info.Usb = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })

    # --- 阶段 ---
    if (-not $info.Gbossys) {
        $info.Stage = 0
        $info.StageName = '尚未安装'
        $info.Next = 'flash -> prep'
        $info.NextWhy = '先把镜像写进 U 盘并进入安装模式'
    }
    elseif ($info.EspKernel -ne $Script:KernelSize -or $info.EspGrub -lt 0) {
        $info.Stage = 1
        $info.StageName = '分区已建，安装未完成'
        $info.Next = 'prep'
        $info.NextWhy = '补 ESP 内核后重启进安装器选 Update 续装，装完再 finish'
    }
    elseif ($info.EspGrub -ne $Script:Grub8sSize) {
        $info.Stage = 2
        $info.StageName = '安装完成，用自建 GRUB 菜单'
        $info.Next = 'menu'
        $info.NextWhy = '改用 Grub2Win 统一菜单，gbOS86 侧 0 秒直进'
    }
    else {
        $info.Stage = 3
        $info.StageName = '已配置完成'
        $info.Next = '(无)'
        $info.NextWhy = '开机应出现 Grub2Win 菜单；若没有，跑 .\gbos86.ps1 menu 重新置顶'
    }
    return [pscustomobject]$info
}

# ============================================================
#  status
# ============================================================
function Invoke-Status {
    Write-Host ''
    Write-Host ' gbOS86 双系统 —— 体检' -ForegroundColor Cyan
    $s = Get-StageInfo

    Write-Head '磁盘与分区'
    $disk = Get-InternalDisk
    if ($disk) {
        Write-Sub ("内置盘：Disk {0} | {1} | {2:N1} GB | {3}" -f $disk.Number, $disk.FriendlyName, ($disk.Size / 1GB), $disk.PartitionStyle)
        Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue |
            Sort-Object PartitionNumber |
            ForEach-Object {
                $vol = Get-Volume -Partition $_ -ErrorAction SilentlyContinue
                $label = if ($vol) { $vol.FileSystemLabel } else { '' }
                $fs = if ($vol) { $vol.FileSystem } else { '' }
                $letter = if ($vol -and $vol.DriveLetter) { "$($vol.DriveLetter):" } else { '' }
                Write-Sub ("  p{0}  {1,10:N1} GB  {2,-8} {3,-10} {4,3} {5}" -f $_.PartitionNumber, ($_.Size / 1GB), $fs, $label, $letter, $_.Type)
            }
    } else { Write-Warn2 '找不到内置磁盘' }

    Write-Head 'gbOS86 安装状态'
    if ($s.Gbossys) { Write-Ok ("GBOSSYS {0:N2} GB（盘符 {1}）" -f ($s.Gbossys.Size / 1GB), $(if ($s.Gbossys.DriveLetter) { $s.Gbossys.DriveLetter + ':' } else { '无' })) }
    else { Write-Warn2 'GBOSSYS 卷不存在 —— 还没分区' }
    if ($s.GbosData) { Write-Ok ("GBOS_DATA {0:N1} GB" -f ($s.GbosData.Size / 1GB)) }
    else { Write-Warn2 'GBOS_DATA 卷未识别（ext4，Windows 下正常不可见）' }

    Write-Head 'ESP \EFI\gbos86\'
    if ($s.Esp) {
        Show-Artifact 'BOOTX64.EFI（内核）  ' $s.EspKernel $Script:KernelSize
        Show-Artifact 'grubx64.efi（我们的）' $s.EspGrub $Script:Grub8sSize
        Show-Artifact 'acpi_override.cpio   ' $s.EspCpio -1
    } else { Write-Bad '找不到内置 ESP' }

    Write-Head '启动项'
    if (-not (Test-Admin)) {
        Write-Warn2 '读取启动项需要管理员权限，本项跳过（其余检查照常）'
    }
    elseif ($s.BootmgrPath) { Write-Sub "{bootmgr}.path = $($s.BootmgrPath)" }
    if ($s.BootmgrPath -match 'grub2win') { Write-Ok 'Grub2Win 已接管 {bootmgr}' }
    elseif (Test-Admin -and $s.BootmgrPath) { Write-Warn2 'Grub2Win 尚未接管 {bootmgr}（可能没安装）' }
    if ($s.Grub2WinDir) {
        Write-Ok "Grub2Win 目录存在：$($s.Grub2WinDir)"
        $cc = Join-Path $s.Grub2WinDir 'windata\customconfigs\GoogleBookOS.cfg'
        if (Test-Path -LiteralPath $cc) { Write-Ok '自定义菜单项 GoogleBookOS.cfg 已存在' }
        else { Write-Warn2 '缺少 Grub2Win 自定义菜单项（见 docs 里的写法）' }
    } else { Write-Warn2 'C:\grub2 不存在 —— Grub2Win 未安装' }
    if (Test-Admin) {
        $fw = (& bcdedit.exe /enum firmware 2>&1 | Out-String)
        $first = ''
        foreach ($l in ($fw -split "`r?`n")) { if ($l -match '^\s*displayorder\s+(\{.+?\})') { $first = $Matches[1]; break } }
        if ($first) {
            if ($first -eq '{bootmgr}') { Write-Ok '固件第一启动项 = {bootmgr}（Grub2Win）' }
            else { Write-Warn2 "固件第一启动项 = $first（不是 {bootmgr}）" }
        }
    }

    Write-Head 'U 盘'
    if ($s.Usb.Count -eq 0) { Write-Warn2 '未插入 U 盘' }
    else {
        foreach ($d in $s.Usb) {
            $ev = Get-UsbEspVolume $d
            $hasGrub = $false
            $hasAcpi = $false
            if ($ev) {
                $hasGrub = [IO.File]::Exists($ev.Root + 'EFI\BOOT\BOOTX64.EFI')
                $hasAcpi = [IO.File]::Exists($ev.Root + 'EFI\BOOT\acpi_override.cpio')
            }
            Write-Sub ("Disk {0} | {1} | {2:N1} GB | EFI: GRUB={3} ACPI={4}" -f $d.Number, $d.FriendlyName, ($d.Size / 1GB), $hasGrub, $hasAcpi)
        }
        $cfg = Get-UsbGbosCfg
        if ($cfg -and (Test-Path -LiteralPath $cfg)) {
            $mode = ([regex]::Match([IO.File]::ReadAllText($cfg), '(?m)^MODE=(\w+)')).Groups[1].Value
            if ($mode -eq 'install') { Write-Warn2 'U 盘处于 MODE=install（插上开机会自动进安装器）' }
            else { Write-Ok "U 盘 MODE=$mode（安全）" }
        }
    }

    Write-Head '结论'
    Write-Host ("  阶段 {0}/3：{1}" -f $s.Stage, $s.StageName) -ForegroundColor Cyan
    Write-Sub $s.NextWhy
    if ($s.Next -ne '(无)') { Write-Next "下一步：.\gbos86.ps1 $($s.Next)" }
    else { Write-Host '  一切就绪，重启实测吧。' -ForegroundColor Green }
    Write-Host ''
}

# ============================================================
#  build
# ============================================================
function Invoke-Build {
    Write-Head '构建 gbOS86 镜像'
    $bd = Resolve-BuildDir
    if (-not $bd) { Fail '找不到构建树（需要含 build.sh 的目录）。用 -BuildDir 指定。' }
    Write-Info "构建树：$bd"

    $wslList = (& wsl.exe -l -q 2>&1 | Out-String)
    if ($wslList -notmatch [regex]::Escape($Wsl)) {
        Write-Bad "WSL 里没有发行版 '$Wsl'。先安装："
        Write-Sub "wsl --install -d $Wsl"
        Write-Sub '然后迁移到 D 盘（C 盘空间不够 7.3GB 镜像 + 6.3GB 产物）'
        exit 1
    }
    Write-Ok "WSL 发行版：$Wsl"

    $script = Join-Path $bd 'build-in-debian.sh'
    if (-not (Test-Path -LiteralPath $script)) {
        Fail "缺少 build-in-debian.sh。可手动执行：wsl -d $Wsl -u root -- bash -lc `"cd <构建树> && ./build.sh --standard -y`""
    }

    $mnt = '/mnt/' + $bd.Substring(0, 1).ToLower() + ($bd.Substring(2) -replace '\\', '/')
    $sh = "$mnt/build-in-debian.sh"
    Write-Info "在 WSL 内执行：bash $sh"
    Write-Info '（首次构建会下载约 7.3 GB，1-2 小时；支持断点续传）'
    Write-Host ''
    & wsl.exe -d $Wsl -u root -- bash -lc "bash '$sh'"
    if ($LASTEXITCODE -ne 0) { Fail "构建失败（退出码 $LASTEXITCODE）。看上面的输出。" }

    Write-Head '产物'
    $dist = Join-Path $bd 'dist'
    if (Test-Path -LiteralPath $dist) {
        Get-ChildItem -LiteralPath $dist -Filter '*.img' | Sort-Object LastWriteTime -Descending |
            ForEach-Object { Write-Ok ("{0}  {1:N2} GB  {2}" -f $_.Name, ($_.Length / 1GB), $_.LastWriteTime) }
    }
    Write-Next '下一步：.\gbos86.ps1 flash'
}

# ============================================================
#  flash
# ============================================================
function Invoke-Flash {
    Assert-Admin
    Write-Head '整盘写入 U 盘'

    $Image = Get-DefaultImage
    if (-not $Image) { Fail '找不到镜像（dist 下没有 .img，也没用 -Image 指定）。先跑：.\gbos86.ps1 build' }
    $srcLen = (Get-Item -LiteralPath $Image).Length
    Write-Info ("镜像：$Image  ({0:N2} GB)" -f ($srcLen / 1GB))

    $usb = Get-UsbDisk
    Write-Warn2 ("目标：Disk {0} | {1} | {2:N1} GB | 将清空整盘" -f $usb.Number, $usb.FriendlyName, ($usb.Size / 1GB))
    if ($srcLen -gt $usb.Size) { Fail '镜像比 U 盘大。' }
    Confirm-Action '这会清空该 U 盘上的全部数据。'

    Write-Info '[1/4] 清除分区表'
    try { Clear-Disk -Number $usb.Number -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop }
    catch {
        $tmp = [IO.Path]::GetTempFileName()
        Set-Content -LiteralPath $tmp -Value "select disk $($usb.Number)`r`nclean" -Encoding ASCII
        & diskpart.exe /s $tmp | Out-Null
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2

    Write-Info ("[2/4] 写入 {0:N2} GB 到 \\.\PhysicalDrive{1}" -f ($srcLen / 1GB), $usb.Number)
    $fs = [IO.File]::Open('\\.\PhysicalDrive' + $usb.Number, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
    try {
        $src = [IO.File]::OpenRead($Image)
        try {
            $buf = New-Object byte[] (4 * 1024 * 1024)
            $written = [long]0; $last = -1
            while ($true) {
                $n = $src.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                $fs.Write($buf, 0, $n)
                $written += $n
                $pct = [int](100 * $written / $srcLen)
                if ($pct -ge $last + 10 -or $pct -eq 100) { $last = $pct; Write-Sub "写入 $pct%" }
            }
            $fs.Flush($true)
            Write-Host ''
            Write-Ok ("已写入 {0:N0} 字节" -f $written)
        } finally { $src.Close() }
    } finally { $fs.Close() }

    if (-not $SkipVerify) {
        Write-Info '[3/4] 回读校验（6 GB，需要几分钟）'
        $expect = (Get-FileHash -Algorithm SHA256 -LiteralPath $Image).Hash.ToLower()
        $fs = [IO.File]::Open('\\.\PhysicalDrive' + $usb.Number, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $sha = [Security.Cryptography.SHA256]::Create()
            $buf = New-Object byte[] (4 * 1024 * 1024)
            $done = [long]0
            while ($done -lt $srcLen) {
                $want = [int][Math]::Min([long]$buf.Length, ($srcLen - $done))
                $n = $fs.Read($buf, 0, $want)
                if ($n -le 0) { break }
                [void]$sha.TransformBlock($buf, 0, $n, $null, 0)
                $done += $n
            }
            [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
            $actual = -join ($sha.Hash | ForEach-Object { $_.ToString('x2') })
        } finally { $fs.Close() }
        if ($actual -ne $expect) { Fail "校验失败：期望 $expect，实际 $actual。别用这个 U 盘，重跑 flash。" }
        Write-Ok '校验通过'
    } else { Write-Warn2 '[3/4] 已跳过校验' }

    Write-Info '[4/4] 部署触控板/键盘修复引导'
    Update-HostStorageCache -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    Set-Disk -Number $usb.Number -IsOffline $false -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    $usbEsp = $null
    for ($i = 0; $i -lt 10 -and -not $usbEsp; $i++) {
        $usbEsp = Get-UsbEspVolume (Get-Disk -Number $usb.Number)
        if (-not $usbEsp) { Start-Sleep -Seconds 2 }
    }
    if (-not $usbEsp) { Write-Warn2 '看不到 U 盘的 EFI 分区，跳过引导部署。拔插 U 盘后跑：.\gbos86.ps1 flash -UsbDisk X -SkipVerify（或手动跑 legacy\install-usb-grub.ps1）' }
    else {
        $grub = Resolve-Artifact 'esp\usb-bootx64-install.efi'
        if (-not $grub) { $grub = Resolve-Artifact 'bootx64.efi' }
        $cpio = Resolve-Artifact 'acpi_override.cpio'
        $bootDir = $usbEsp.Root + 'EFI\BOOT'
        if (-not [IO.Directory]::Exists($bootDir)) { [void][IO.Directory]::CreateDirectory($bootDir) }

        # 原内核另存（首次）
        $boot = Join-Path $bootDir 'BOOTX64.EFI'
        $kern = Join-Path $bootDir 'GBOSKRN.EFI'
        if (-not [IO.File]::Exists($kern) -and [IO.File]::Exists($boot)) {
            [IO.File]::Copy($boot, $kern)
            Write-Ok '原内核已另存为 EFI\BOOT\GBOSKRN.EFI'
        }
        if (-not $grub) { Write-Warn2 '找不到 GRUB 文件，跳过（见 fix\esp\）' }
        else { Copy-ToEsp $grub $boot; Write-Ok 'GRUB（安装模式）-> EFI\BOOT\BOOTX64.EFI' }

        if ($cpio) {
            $kd = Join-Path $bootDir 'acpi_override.cpio'
            if ([IO.File]::Exists($kd)) { [IO.File]::SetAttributes($kd, [IO.FileAttributes]::Normal) }
            [IO.File]::Copy($cpio, $kd, $true)
            Write-Ok 'acpi_override.cpio -> EFI\BOOT\'
        } else { Write-Warn2 '找不到 acpi_override.cpio（触控板修复会缺失）' }
    }

    Write-Head '下一步'
    Write-Next '.\gbos86.ps1 prep'
    Write-Sub '然后重启：F12 -> 选 U 盘（UEFI），GRUB 5 秒后自动进安装器。'
}

# ============================================================
#  prep
# ============================================================
function Invoke-Prep {
    Assert-Admin
    $s = Get-StageInfo

    if (-not $s.Gbossys) {
        # ---------- 首次安装：准备 U 盘 ----------
        Write-Head '准备首次安装（U 盘侧）'
        $usb = Get-UsbDisk
        $usbEsp = Get-UsbEspVolume $usb
        if (-not $usbEsp) { Fail 'U 盘上没有 EFI 分区，先跑 flash。' }

        # 1) 内核进 EFI\gbos86\
        $kernel = Resolve-KernelFile
        if (-not $kernel) { Fail "找不到内核（期望 $Script:KernelSize 字节）。先跑 flash，或用 -FixDir 指定含 GBOSKRN.EFI 的目录。" }
        Write-Ok "内核来源：$kernel"
        $gdir = $usbEsp.Root + 'EFI\gbos86'
        if (-not [IO.Directory]::Exists($gdir)) { [void][IO.Directory]::CreateDirectory($gdir) }
        Copy-ToEsp $kernel (Join-Path $gdir 'BOOTX64.EFI')
        Write-Ok '内核 ->  U 盘 EFI\gbos86\BOOTX64.EFI（安装器靠它认内核）'

        # 2) 安装模式 GRUB
        $grub = Resolve-Artifact 'esp\usb-bootx64-install.efi'
        if ($grub) {
            Copy-ToEsp $grub ($usbEsp.Root + 'EFI\BOOT\BOOTX64.EFI')
            Write-Ok '安装版 GRUB -> EFI\BOOT\BOOTX64.EFI（5 秒自动进安装）'
        } else { Write-Warn2 '缺少 esp\usb-bootx64-install.efi，GRUB 未更新' }

        # 3) gbos.cfg 进入安装模式
        $cfg = Get-UsbGbosCfg
        if (-not $cfg -or -not (Test-Path -LiteralPath $cfg)) { Fail '找不到 U 盘的 gbos\gbos.cfg。U 盘内容不完整？' }
        $fx = Resolve-FixDir
        if ($fx) {
            $bkDir = Join-Path $fx 'backup-install'
            New-Item -ItemType Directory -Force -Path $bkDir | Out-Null
            $bk = Join-Path $bkDir 'gbos.cfg.before-install'
            if (-not (Test-Path -LiteralPath $bk)) { Copy-Item -LiteralPath $cfg -Destination $bk -Force; Write-Ok "gbos.cfg 已备份 -> $bk" }
        }
        Set-UsbGbosMode 'install'
        if (-not $InstallDisk) {
            $internal = Get-InternalDisk
            $InstallDisk = if ($internal -and $internal.BusType -eq 'NVMe') { 'nvme0n1' } elseif ($internal) { 'sda' } else { 'nvme0n1' }
        }
        Add-UsbGbosKeys @('GBOS_INSTALL_MODE=dualboot', "INSTALL_DISK=$InstallDisk")
        Write-Ok "已写入：MODE=install / GBOS_INSTALL_MODE=dualboot / INSTALL_DISK=$InstallDisk"

        Write-Head '下一步'
        Write-Next '重启 -> F12 -> U 盘（UEFI）。安装器会自动分区并复制。'
        Write-Sub '出现 "successfully installed ... alongside existing OS" 后按提示关机，然后进 Windows 跑 finish。'
        Write-Sub '若中途报 mount EFI failed：正常，重启后跑 .\gbos86.ps1 prep（会自动切到续装）- 再选 Update。'
    }
    else {
        # ---------- 续装：补 Update 分支前置条件 ----------
        Write-Head '准备续装（Update 分支）'
        $kernel = Resolve-KernelFile
        if (-not $kernel) { Fail '找不到内核文件。' }
        $letter = Mount-EspLetter
        try {
            $gdir = "${letter}:\EFI\gbos86"
            if (-not (Test-Path -LiteralPath $gdir)) { New-Item -ItemType Directory -Force -Path $gdir | Out-Null }
            Copy-ToEsp $kernel (Join-Path $gdir 'BOOTX64.EFI')
            $len = Get-FileLen (Join-Path $gdir 'BOOTX64.EFI')
            if ($len -ne $Script:KernelSize) { Fail "内核写入后大小 $len 不对。" }
            Write-Ok '内核 -> 内置 ESP\EFI\gbos86\BOOTX64.EFI'
        } finally { Dismount-EspLetter $letter }

        # metadata.img 放 GBOSSYS
        $meta = Resolve-Artifact 'metadata.img'
        if (-not $meta) {
            Write-Info '缺少 metadata.img，尝试用 WSL 生成（64 MB ext4）'
            $fx = Resolve-FixDir
            if (-not $fx) { Fail '无法生成 metadata.img：连 fix 目录都找不到。' }
            $meta = Join-Path $fx 'metadata.img'
            $mp = '/mnt/' + $fx.Substring(0, 1).ToLower() + ($fx.Substring(2) -replace '\\', '/')
            & wsl.exe -d $Wsl -u root -- bash -lc "dd if=/dev/zero of='$mp/metadata.img' bs=1M count=64 status=none && mke2fs -t ext4 -L GBOS_META -F -q '$mp/metadata.img'"
            if ((Get-FileLen $meta) -ne $Script:MetaSize) { Fail 'metadata.img 生成失败。' }
            Write-Ok '已生成 metadata.img'
        }

        $sysVol = $s.Gbossys
        $sysRoot = if ($sysVol.DriveLetter) { "$($sysVol.DriveLetter):\" } else { $null }
        $tmpLetter = $null
        if (-not $sysRoot) {
            $tmpLetter = Find-FreeLetter
            if (-not $tmpLetter) { Fail '没有空闲盘符挂载 GBOSSYS。' }
            $volPath = $sysVol.UniqueId
            if (-not $volPath.EndsWith('\')) { $volPath += '\' }
            & mountvol.exe "${tmpLetter}:" $volPath 2>&1 | Out-Null
            Start-Sleep -Milliseconds 800
            if (-not (Test-Path "${tmpLetter}:\")) { Fail 'GBOSSYS 挂载失败。' }
            $sysRoot = "${tmpLetter}:\"
        }
        try {
            $gSys = Join-Path $sysRoot 'gbos'
            if (-not (Test-Path -LiteralPath $gSys)) { New-Item -ItemType Directory -Force -Path $gSys | Out-Null }
            $logs = Join-Path $gSys 'logs'
            if (-not (Test-Path -LiteralPath $logs)) { New-Item -ItemType Directory -Force -Path $logs | Out-Null }
            Copy-Item -LiteralPath $meta -Destination (Join-Path $gSys 'metadata.img') -Force
            Write-Ok 'metadata.img -> GBOSSYS\gbos\metadata.img'
            Get-ChildItem -LiteralPath $gSys | Select-Object Name, Length | Format-Table -AutoSize | Out-String | Write-Host
        } finally {
            if ($tmpLetter) { try { & mountvol.exe "${tmpLetter}:" /d 2>&1 | Out-Null } catch { } }
        }

        Write-Head '下一步'
        Write-Next '重启 -> F12 -> U 盘 -> 安装器显示 "Found an existing gbOS86 install" 时在 choice> 输入 1 回车。'
        Write-Sub 'Verifying 阶段屏幕不输出进度，属正常：另开窗口 wc -l install.log 看行数在涨就别关机。'
        Write-Sub '完成后进 Windows 跑 .\gbos86.ps1 finish'
    }
}

# ============================================================
#  finish
# ============================================================
function Invoke-Finish {
    Assert-Admin
    Write-Head '安装收尾'
    $s = Get-StageInfo
    if (-not $s.Gbossys) { Fail '找不到 GBOSSYS 卷 —— 安装还没成功，先跑 prep 完成安装。' }

    $grub = Resolve-Artifact 'esp\grubx64.efi'
    $cpio = Resolve-Artifact 'acpi_override.cpio'
    $kernel = Resolve-KernelFile
    if (-not $grub) { Fail '缺少 esp\grubx64.efi（8 秒菜单版）。' }
    if (-not $cpio) { Write-Warn2 '缺少 acpi_override.cpio，触控板修复会缺失' }
    if (-not $kernel) { Fail '缺少内核文件。' }

    $letter = Mount-EspLetter
    try {
        $gdir = "${letter}:\EFI\gbos86"
        if (-not (Test-Path -LiteralPath $gdir)) { New-Item -ItemType Directory -Force -Path $gdir | Out-Null }

        Copy-ToEsp $grub (Join-Path $gdir 'grubx64.efi')
        Write-Ok 'grubx64.efi -> ESP\EFI\gbos86\'
        if ($cpio) { Copy-ToEsp $cpio (Join-Path $gdir 'acpi_override.cpio'); Write-Ok 'acpi_override.cpio -> ESP\EFI\gbos86\' }

        $kd = Join-Path $gdir 'BOOTX64.EFI'
        if ((Get-FileLen $kd) -ne $Script:KernelSize) {
            Copy-ToEsp $kernel $kd
            Write-Ok '内核 -> ESP\EFI\gbos86\BOOTX64.EFI'
        } else { Write-Ok 'ESP 内核已在且大小正确' }

        Get-ChildItem -LiteralPath $gdir | Select-Object Name, Length | Format-Table -AutoSize | Out-String | Write-Host

        Write-Info '创建固件启动项 "gbOS86 GRUB"'
        $out = (& bcdedit.exe /copy '{bootmgr}' /d 'gbOS86 GRUB' 2>&1 | Out-String).Trim()
        if ($out -notmatch '\{[0-9a-fA-F\-]{36}\}') { Write-Bad 'bcdedit 未返回 GUID，启动项未创建'; Write-Sub $out }
        else {
            $guid = $Matches[0]
            foreach ($el in @('locale', 'inherit', 'default', 'resumeobject', 'displayorder', 'toolsdisplayorder', 'timeout')) {
                & bcdedit.exe /deletevalue $guid $el 2>&1 | Out-Null
            }
            & bcdedit.exe /set $guid device "partition=${letter}:" 2>&1 | Out-Null
            & bcdedit.exe /set $guid path '\EFI\gbos86\grubx64.efi' 2>&1 | Out-Null
            & bcdedit.exe /set '{fwbootmgr}' displayorder $guid /addfirst 2>&1 | Out-Null
            Write-Ok "启动项已创建并置顶：$guid"
        }
    } finally { Dismount-EspLetter $letter }

    # 还原 U 盘配置
    $fx = Resolve-FixDir
    if ($fx) {
        $bk = Join-Path $fx 'backup-install\gbos.cfg.before-install'
        $cfg = Get-UsbGbosCfg
        if ((Test-Path -LiteralPath $bk) -and $cfg) {
            try {
                if ([IO.File]::Exists($cfg)) { [IO.File]::SetAttributes($cfg, [IO.FileAttributes]::Normal) }
                [IO.File]::Copy($bk, $cfg, $true)
                Write-Ok 'U 盘 gbos.cfg 已还原（MODE=ask）'
            } catch { Write-Warn2 "还原 U 盘配置失败：$($_.Exception.Message)" }
        } else { $null = Set-UsbGbosMode 'ask' }
    }

    Write-Head '下一步'
    Write-Next '.\gbos86.ps1 menu'
    Write-Sub '或者先重启验证：开机应出现 GRUB 菜单（默认 8 秒进 gbOS86，第三项 Windows 11）。'
}

# ============================================================
#  menu
# ============================================================
function Invoke-Menu {
    Assert-Admin
    Write-Head '切换 Grub2Win 菜单'

    $grub0 = Resolve-Artifact 'esp\grubx64-0s.efi'
    if (-not $grub0) { Fail '缺少 esp\grubx64-0s.efi（0 秒直进版）。' }

    $letter = Mount-EspLetter
    try {
        $gdir = "${letter}:\EFI\gbos86"
        if (-not (Test-Path -LiteralPath $gdir)) { Fail "找不到 $gdir —— 先跑 finish。" }
        $dst = Join-Path $gdir 'grubx64.efi'
        if (Test-Path -LiteralPath $dst) {
            Copy-Item -LiteralPath $dst -Destination (Join-Path $gdir 'grubx64.prev.efi') -Force
            Write-Ok '旧 grubx64.efi 已备份为 grubx64.prev.efi'
        }
        Copy-ToEsp $grub0 $dst
        if ((Get-FileLen $dst) -ne $Script:Grub8sSize) { Fail '写入后大小不对。' }
        Write-Ok '0 秒直进版 grubx64.efi 已写入'
    } finally { Dismount-EspLetter $letter }

    if (-not (Test-Path 'C:\grub2')) {
        Write-Warn2 'C:\grub2 不存在 —— Grub2Win 没装。先装（grub2win.com），再跑一次 menu。'
        Write-Sub '此时仍可用自建 GRUB 菜单启动，别忘了 finish 已建好启动项。'
    } else {
        $cc = 'C:\grub2\windata\customconfigs\GoogleBookOS.cfg'
        if (-not (Test-Path -LiteralPath $cc)) {
            New-Item -ItemType Directory -Force -Path (Split-Path $cc) | Out-Null
            $body = "search --no-floppy --file --set=root /EFI/gbos86/grubx64.efi`r`nchainloader /EFI/gbos86/grubx64.efi`r`n"
            [IO.File]::WriteAllText($cc, $body, [Text.Encoding]::ASCII)
            Write-Ok '已写入 Grub2Win 自定义菜单项 GoogleBookOS.cfg'
            Write-Warn2 '注意：需要打开 Grub2Win -> Manage Boot Menu -> Apply 让它重新生成 grub.cfg'
        } else { Write-Ok 'Grub2Win 自定义菜单项已存在' }
    }

    & bcdedit.exe /set '{fwbootmgr}' displayorder '{bootmgr}' /addfirst 2>&1 | Out-Null
    Write-Ok '{bootmgr}（Grub2Win）已置顶'

    Write-Head '当前固件启动顺序'
    $fw = (& bcdedit.exe /enum firmware 2>&1 | Out-String) -split "`r?`n"
    $show = $false
    foreach ($l in $fw) {
        if ($l -match 'displayorder') { $show = $true }
        if ($show -and $l.Trim()) { Write-Sub $l.Trim() }
        if ($show -and $l -match '^timeout') { break }
    }

    Write-Head '下一步'
    Write-Next '重启实测：Grub2Win 菜单 -> GoogleBook OS -> 0 秒进 Android'
    Write-Sub '回退：F12 选 Windows Boot Manager；或把 grubx64.prev.efi 改回 grubx64.efi。'
}

# ============================================================
#  backup / restore
# ============================================================
function Invoke-Backup {
    Assert-Admin
    $dir = Join-Path $Script:Root 'backup'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Write-Head "备份 ESP 与 BCD -> $dir"

    $letter = Mount-EspLetter
    try {
        $dst = Join-Path $dir 'ESP'
        if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        & robocopy.exe "${letter}:\" $dst /E /NFL /NDL /NJH /NJS /R:1 /W:1 | Out-Null
        Write-Ok 'ESP 已复制'
    } finally { Dismount-EspLetter $letter }

    & bcdedit.exe /export (Join-Path $dir 'BCD-backup') 2>&1 | Out-Null
    Write-Ok 'BCD 已导出'
    Write-Next "彻底回滚：.\gbos86.ps1 restore"
}

function Invoke-Restore {
    Assert-Admin
    $dir = Join-Path $Script:Root 'backup'
    $src = Join-Path $dir 'ESP'
    if (-not (Test-Path -LiteralPath $src)) { Fail "没有找到备份：$src（先跑 backup）" }
    Write-Warn2 '这会用备份覆盖 ESP 与 BCD。'
    Confirm-Action '确认恢复？'

    $letter = Mount-EspLetter
    try {
        & robocopy.exe $src "${letter}:\" /E /IS /IT /NFL /NDL /NJH /NJS /R:1 /W:1 | Out-Null
        Write-Ok 'ESP 已恢复'
    } finally { Dismount-EspLetter $letter }

    $bcd = Join-Path $dir 'BCD-backup'
    if (Test-Path -LiteralPath $bcd) {
        & bcdedit.exe /import $bcd 2>&1 | Out-Null
        Write-Ok 'BCD 已恢复'
    } else { Write-Warn2 '没找到 BCD 备份' }
}

# ============================================================
#  镜像与重启续跑
# ============================================================
function Get-DefaultImage {
    if ($Image) {
        if (-not (Test-Path -LiteralPath $Image)) { Fail "镜像不存在：$Image" }
        return (Resolve-Path -LiteralPath $Image).Path
    }
    $bd = Resolve-BuildDir
    if (-not $bd) { return $null }
    $dist = Join-Path $bd 'dist'
    if (-not (Test-Path -LiteralPath $dist)) { return $null }
    $img = Get-ChildItem -LiteralPath $dist -Filter '*.img' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '-orig' } | Sort-Object Length -Descending | Select-Object -First 1
    if (-not $img) { return $null }
    return $img.FullName
}

function Get-ResumeCmdPath { return (Join-Path $Script:Root 'resume.cmd') }

function Register-Resume {
    $scriptPath = Join-Path $Script:Root 'gbos86.ps1'
    $cmdPath = Get-ResumeCmdPath
    $body = @"
@echo off
rem 由 gbos86.ps1 自动生成：重启进入 Windows 后自动续跑全自动安装
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$scriptPath','auto'"
"@
    [IO.File]::WriteAllText($cmdPath, $body, [Text.Encoding]::ASCII)
    try {
        New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce' `
            -Name 'gbos86-auto-resume' -Value "`"$cmdPath`"" -PropertyType String -Force | Out-Null
        Write-Ok '已注册开机自动续跑（下次登录会弹一次 UAC，点「是」即可）'
    } catch {
        Write-Warn2 "注册自动续跑失败（$($_.Exception.Message)）——重启后手动双击 gbos86.cmd 也行"
    }
}

function Clear-Resume {
    try { Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce' -Name 'gbos86-auto-resume' -ErrorAction SilentlyContinue } catch { }
    $cmdPath = Get-ResumeCmdPath
    if (Test-Path -LiteralPath $cmdPath) { Remove-Item -LiteralPath $cmdPath -Force -ErrorAction SilentlyContinue }
}

function Invoke-RebootPrompt([string]$why) {
    Write-Head '需要重启才能继续'
    Write-Sub $why
    Write-Host ''
    Register-Resume
    Write-Sub '重启后：本机开机 -> F12 -> 选 U 盘（UEFI）'
    if ($Yes) { return }
    Write-Host ''
    $ans = Read-Host '  现在重启吗？[y/N]'
    if ($ans -match '^[yY]') {
        Write-Info '3 秒后重启...'
        Start-Sleep -Seconds 3
        Restart-Computer -Force
    } else {
        Write-Info '好的，重启后双击 gbos86.cmd（或重新运行本命令）继续。'
    }
}

# ============================================================
#  一键全自动
# ============================================================
function Invoke-Auto {
    Assert-Admin
    Clear-Resume
    for ($round = 1; $round -le 5; $round++) {
        $s = Get-StageInfo
        Write-Head "全自动 · 第 $round 轮 · 当前阶段 $($s.Stage)/3：$($s.StageName)"

        if ($s.Stage -eq 0) {
            $img = Get-DefaultImage
            if (-not $img) {
                Write-Info '还没有镜像，先构建（首次 1–2 小时，需要 WSL + 约 7.3 GB 下载）'
                if (-not $Yes) { Confirm-Action '现在开始构建？' }
                Invoke-Build
                $img = Get-DefaultImage
                if (-not $img) { Fail '构建完成但没找到 .img 产物。' }
            } else {
                Write-Ok "已有镜像：$(Split-Path $img -Leaf)"
            }
            Invoke-Flash
            Invoke-Prep
            Invoke-RebootPrompt '安装器会在 U 盘启动后自动分区并复制（5–15 分钟，中途不输出进度是正常的）'
            return
        }

        if ($s.Stage -eq 1) {
            Write-Warn2 '上次安装中断（大概率是 mount EFI failed，属已知 bug）'
            Write-Sub '本次会自动补齐续装条件，然后需要再从 U 盘启动一次。'
            Invoke-Prep
            Invoke-RebootPrompt '再从 U 盘启动，安装器问 "Found an existing gbOS86 install" 时输入 1 回车（这一步必须手动按一下）'
            return
        }

        if ($s.Stage -eq 2) {
            Invoke-Finish
            Invoke-Menu
            Clear-Resume
            Write-Head '全部完成'
            Write-Ok '重启后应出现 Grub2Win 菜单：Windows 11 / GoogleBook OS'
            Write-Sub '回退：开机 F12 选 Windows Boot Manager'
            return
        }

        Write-Ok '已经是完成状态，不用再动。'
        Clear-Resume
        return
    }
}

# ============================================================
#  交互菜单
# ============================================================
function Show-Menu {
    while ($true) {
        Clear-Host
        $s = Get-StageInfo
        Write-Host ''
        Write-Host '  ╔══════════════════════════════════════════════════╗' -ForegroundColor Cyan
        Write-Host '  ║        gbOS86 双系统安装 · HONOR MagicBook       ║' -ForegroundColor Cyan
        Write-Host '  ╚══════════════════════════════════════════════════╝' -ForegroundColor Cyan
        Write-Host ''
        Write-Host ("   当前状态：阶段 {0}/3  {1}" -f $s.Stage, $s.StageName) -ForegroundColor Yellow
        Write-Host ("   建议操作：{0}" -f $(if ($s.Next -ne '(无)') { $s.Next } else { '无（已完成）' })) -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '   ── 推荐 ──────────────────────────────────────────' -ForegroundColor DarkGray
        Write-Host '    [1]  一键全自动（中途只在必须重启时停下）' -ForegroundColor Green
        Write-Host ''
        Write-Host '   ── 单步 ──────────────────────────────────────────' -ForegroundColor DarkGray
        Write-Host '    [2]  体检（看磁盘 / ESP / 启动项详情）'
        Write-Host '    [3]  构建镜像'
        Write-Host '    [4]  写 U 盘（会清空 U 盘）'
        Write-Host '    [5]  准备安装'
        Write-Host '    [6]  安装收尾'
        Write-Host '    [7]  切换 Grub2Win 菜单'
        Write-Host ''
        Write-Host '   ── 其他 ──────────────────────────────────────────' -ForegroundColor DarkGray
        Write-Host '    [8]  备份 ESP 与 BCD'
        Write-Host '    [9]  从备份恢复'
        Write-Host '    [H]  帮助 / 参数说明'
        Write-Host '    [Q]  退出'
        Write-Host ''
        $c = Read-Host '  请输入选项'
        Write-Host ''

        $needAdmin = @('1', '4', '5', '6', '7', '8', '9')
        if ($needAdmin -contains $c.ToUpper() -and -not (Test-Admin)) {
            Write-Bad '这个操作需要管理员权限。请关掉本窗口，右键 PowerShell -> 以管理员身份运行，再双击 gbos86.cmd。'
            Read-Host '  按回车返回菜单' | Out-Null
            continue
        }

        try {
            switch ($c.ToUpper()) {
                '1' { Invoke-Auto; Read-Host '  按回车返回菜单' | Out-Null }
                '2' { Invoke-Status; Read-Host '  按回车返回菜单' | Out-Null }
                '3' { Invoke-Build; Read-Host '  按回车返回菜单' | Out-Null }
                '4' { Invoke-Flash; Read-Host '  按回车返回菜单' | Out-Null }
                '5' { Invoke-Prep; Read-Host '  按回车返回菜单' | Out-Null }
                '6' { Invoke-Finish; Read-Host '  按回车返回菜单' | Out-Null }
                '7' { Invoke-Menu; Read-Host '  按回车返回菜单' | Out-Null }
                '8' { Invoke-Backup; Read-Host '  按回车返回菜单' | Out-Null }
                '9' { Invoke-Restore; Read-Host '  按回车返回菜单' | Out-Null }
                'H' { Invoke-Help; Read-Host '  按回车返回菜单' | Out-Null }
                'Q' { return }
                default { Write-Warn2 '没有这个选项。'; Start-Sleep -Seconds 1 }
            }
        } catch {
            Write-Bad "执行出错：$($_.Exception.Message)"
            Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
            Read-Host '  按回车返回菜单' | Out-Null
        }
    }
}

# ============================================================
#  help / 分发
# ============================================================
function Invoke-Help {
    Write-Host ''
    Write-Host ' gbOS86 双系统一键工具' -ForegroundColor Cyan
    Write-Host ''
    Write-Host ' 用法：.\gbos86.ps1 <命令> [参数]'
    Write-Host '       .\gbos86.ps1            不带参数 = 打开交互菜单（推荐）'
    Write-Host ''
    Write-Host ' 命令：'
    Write-Host '   auto     一键全自动：按当前阶段推进，只在必须重启时停下，重启后自动续跑'
    Write-Host '   status   体检 + 告诉你下一步（不需要管理员）'
    Write-Host '   build    在 WSL 里构建镜像（不需要管理员）'
    Write-Host '   flash    整盘写 U 盘 + 部署触控板修复引导'
    Write-Host '   prep     准备安装（自动区分首次 / 续装）'
    Write-Host '   finish   安装收尾（ESP 引导 + 启动项 + 还原 U 盘）'
    Write-Host '   menu     切换 Grub2Win（gbOS86 侧 0 秒直进）'
    Write-Host '   backup   备份 ESP 与 BCD'
    Write-Host '   restore  从备份恢复'
    Write-Host '   ui       打开交互菜单'
    Write-Host '   help     本帮助'
    Write-Host ''
    Write-Host ' 常用参数：'
    Write-Host '   -UsbDisk 1        指定 U 盘编号（默认自动挑唯一的 USB 盘）'
    Write-Host '   -Image path.img   指定镜像（默认取 dist 下最大的 .img）'
    Write-Host '   -FixDir path      指定杂项文件目录（GBOSKRN.EFI 等）'
    Write-Host '   -BuildDir path    指定构建树'
    Write-Host '   -Wsl Debian       指定 WSL 发行版'
    Write-Host '   -SkipVerify       写入后跳过回读校验'
    Write-Host '   -Yes              跳过所有交互确认（配合 auto 无人值守）'
    Write-Host ''
    Write-Host ' 典型流程：'
    Write-Host '   全自动：以管理员运行 .\gbos86.ps1 auto   （中间按提示重启两次）'
    Write-Host '   手动：  status -> build -> flash -> prep -> (重启安装) -> finish -> menu'
    Write-Host ''
}

switch ($Command.ToLower()) {
    ''        { Show-Menu }
    'ui'      { Show-Menu }
    'auto'    { Invoke-Auto }
    'status'  { Invoke-Status }
    'build'   { Invoke-Build }
    'flash'   { Invoke-Flash }
    'prep'    { Invoke-Prep }
    'finish'  { Invoke-Finish }
    'menu'    { Invoke-Menu }
    'backup'  { Invoke-Backup }
    'restore' { Invoke-Restore }
    'help'    { Invoke-Help }
    default   { Invoke-Help; exit 1 }
}
