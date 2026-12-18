# ensure-grub2win-first.ps1 —— 确认/设置 Grub2Win 为固件第一启动项（管理员 PowerShell）
# 原理：Grub2Win 安装时把自己的 loader 挂到了 Windows Boot Manager（{bootmgr}）上，
#       所以“第一启动项 = {bootmgr}”就等于“第一启动项 = Grub2Win 菜单”。

$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host '错误：请以管理员身份运行本脚本。'; exit 1 }

function Show-Firmware {
    $lines = ((& bcdedit.exe /enum firmware 2>&1 | Out-String) -split "`r?`n")
    $start = -1; $end = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '固件启动管理器|Firmware Boot Manager') { $start = $i }
        if ($start -ge 0 -and $lines[$i] -match '^timeout\s') { $end = $i; break }
    }
    Write-Host '--- 固件启动管理器（displayorder 就是启动顺序）---'
    if ($start -ge 0 -and $end -ge $start) {
        for ($i = $start; $i -le $end; $i++) { Write-Host ('  ' + $lines[$i].TrimEnd()) }
    } else {
        Write-Host '  (未解析到，请手动看 bcdedit /enum firmware)'
    }
    Write-Host '--- 条目名称对照 ---'
    $cur = $null
    foreach ($l in $lines) {
        $t = $l.Trim()
        if ($t -match '^标识符') {
            if ($t -match '\{[0-9a-fA-F\-]+\}') { $cur = $Matches[0] }
        } elseif ($t -match '^description') {
            $d = ($t -replace '^description\s+', '')
            if ($cur) { Write-Host ("  {0}  {1}" -f $cur, $d) }
        }
    }
}

try {
    Write-Host '=== 修改前 ==='
    Show-Firmware
    Write-Host ''
    Write-Host '=== 把 {bootmgr}（= Grub2Win 菜单）放到第一位 ==='
    $o = (& bcdedit.exe /set '{fwbootmgr}' displayorder '{bootmgr}' /addfirst 2>&1 | Out-String).Trim()
    Write-Host ('  ' + $o)
    Write-Host ''
    Write-Host '=== 修改后 ==='
    Show-Firmware
    Write-Host ''
    Write-Host '说明：固件列表里的第一项通常叫 "Windows Boot Manager"，但它的 loader 已被 Grub2Win 接管'
    Write-Host '      （path = \efi\grub2win\g2bootmgr\gnugrub.kernel64.efi），开机会直接进 Grub2Win 菜单。'
    Write-Host '      Grub2Win 菜单里第 1 项是 Windows，第 2 项是 gbOS86（或按 g）。'
    exit 0
} catch {
    Write-Host "错误：$($_.Exception.Message)"
    exit 1
}
