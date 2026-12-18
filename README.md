# gbOS86 双系统 · 一键安装

在 **HONOR MagicBook 14 2026**（Panther Lake）上，把 Android 桌面系统 **gbOS86** 装进内置硬盘，和 Windows 11 双启动。

**一个脚本，六条命令。** 不用记步骤，脚本会自己判断你走到哪了。

```powershell
git clone https://github.com/bexino/aluminium-dualboot.git
cd aluminium-dualboot
.\gbos86.ps1                 # 先体检，它会告诉你下一步做什么
```

---

## 三十秒看懂

| 你想要的 | 命令 | 管理员 |
|---|---|---|
| 我现在到哪一步了？ | `.\gbos86.ps1` | 否 |
| 构建镜像（1–2 小时，一次性） | `.\gbos86.ps1 build` | 否 |
| 写 U 盘（含触控板修复引导） | `.\gbos86.ps1 flash` | 是 |
| 准备安装 | `.\gbos86.ps1 prep` | 是 |
| 装完收尾 | `.\gbos86.ps1 finish` | 是 |
| 换成 Grub2Win 菜单 | `.\gbos86.ps1 menu` | 是 |

完整流程就一行：

```
build → flash → prep → (重启，安装器自动跑) → finish → menu
```

**只需记住一条**：任何时候不确定，就敲 `.\gbos86.ps1`。它会读取实际磁盘状态，告诉你当前阶段和该跑哪条命令。没有状态文件可以记错，因为它根本不存状态——全部从磁盘现推。

<details>
<summary><b>它到底会做什么</b>（点开）</summary>

```
固件 ──▶ {bootmgr}（Grub2Win 接管）
           └─ Grub2Win 菜单：Windows 11 / GoogleBook OS
                 └─ chainload EFI\gbos86\grubx64.efi（0 秒直进，无菜单）
                       └─ linux BOOTX64.EFI + initrd acpi_override.cpio
                             └─ Android 桌面
```

- 新增两个分区，Windows 的 C:/D:/ESP 一个都不动：`GBOSSYS` 12 GiB（系统）、`GBOS_DATA` 138 GiB（`/data`）。
- 内核留在 `ESP\EFI\gbos86\BOOTX64.EFI`，系统更新换内核时**不会**覆盖我们的 `grubx64.efi`——这是这套布局比「GRUB 占 BOOTX64」更耐更新的原因。
- 触控板 / 键盘 / 指纹三项修复都打进去了：SSDT29 ACPI 覆盖 + 内核参数、Goodix `27c6:6f94` 设备表。
</details>

---

## 三个必须先知道的事实

1. **没有现成镜像。** 流传的 "Aluminium OS" 是泄露 GSI，装不了裸机；能装的是社区移植 gbOS86，必须自己从 Google recovery 镜像构建（`build` 那步）。
2. **Panther Lake + Arc B390 社区零实测。** 我们能跑通是靠固定版本的固件 + 三处修复。**别人同型号也不保证成功。**
3. **第一次 live 验证过不了就停手。** 进不了桌面就把 Windows 留着，别往下做。

---

## 出问题了

先跑 `.\gbos86.ps1` 看阶段，再对号入座：

| 现象 | 真相 | 怎么办 |
|---|---|---|
| 安装器报 `mount EFI failed` | 上游 bug：热改分区表后 `/dev` 节点没刷新。**分区已经建好了** | 重启，再跑 `.\gbos86.ps1 prep`（自动切续装模式），选 `1) Update` |
| `Verifying ...` 像卡死 | 它不输出进度，只写 `install.log` | 另开窗口 `wc -l install.log` 看行数在涨，**别强制关机** |
| 系统无限重启 / 进不了桌面 | CRLF 污染：`patched/MANIFEST` 带 `\r`，5 个补丁全没打 | U 盘 `gbos/` 下所有文本转 LF（见详解） |
| U 盘启动停在 BusyBox | 用 Ventoy 文件引导 raw img，此路不通 | 整盘 dd 写入（`flash` 就是这么做的） |
| 开机还是 8 秒 GRUB 菜单 | `grubx64.efi` 还是旧版 | `.\gbos86.ps1 menu` |
| 触控板 / 键盘不动 | ACPI 覆盖没生效 | 确认 `ESP\EFI\gbos86\acpi_override.cpio` 存在，`finish` 会放 |
| Grub2Win 菜单项消失 | 写进了 `usersection.cfg`，Apply 会清空它 | 用 Custom Code 方式写 `GoogleBookOS.cfg`，`menu` 会自动生成 |
| 想彻底卸载 | — | 删 p5/p6 + `ESP\EFI\gbos86\`，`{bootmgr}` 的 path 别动 |

**回退**：开机 `F12` → `Windows Boot Manager`。或 `.\gbos86.ps1 restore`（需先 `backup`）。

装机前**务必**先备份：`.\gbos86.ps1 backup`。

---

## 文档

| 文件 | 内容 |
|---|---|
| [docs/DETAILS.md](docs/DETAILS.md) | 完整详解：构建踩坑、编译指纹、每个坑的成因与证据 |
| [handoff-1.md](handoff-1.md) / [handoff-2.md](handoff-2.md) | 原始交接记录，遇到疑难先查这里 |
| [report.md](report.md) | 本机硬件详情 |
| [INSTALLATION-GUIDE.md](INSTALLATION-GUIDE.md) | 早期教程，**已过时**（走 Ventoy 路线，实测失败），仅作历史 |
| [legacy/](legacy/) | 合并前的散装脚本，仅供对照，已被 `gbos86.ps1` 取代 |

---

## 上游

- 移植项目：[`linuxkid473/gbos-x86`](https://github.com/linuxkid473/gbos-x86)
- 本机的修复已提 PR：[#164 指纹 27c6:6f94](https://github.com/linuxkid473/gbos-x86/pull/164) · [#165 触控板/键盘文档](https://github.com/linuxkid473/gbos-x86/pull/165)
- 待办：`usb/install.sh` dualboot 分支缺 `gp_rescan`（就是那个 `mount EFI failed`），还没提 PR。

硬件修复参考 [`bexino/magicbook14_fixed`](https://github.com/bexino/magicbook14_fixed)（Apache-2.0）。

> 分区操作有风险，重要数据自己另外备份。这套方案在**一台**机器上验证通过，不构成对其他机型的保证。
