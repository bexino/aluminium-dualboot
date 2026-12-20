# gbOS86-honor-PTL

> Dual-boot gbOS86 (Aluminium OS) alongside Windows 11 on HONOR MagicBook 14 2026: build from Google recovery image, fix touchpad / keyboard / Goodix fingerprint, install to internal NVMe, boot menu via Grub2Win.  
> 
> ---
> 
> 在 **HONOR MagicBook 14 2026**（Panther Lake）上，把 Android 桌面系统 **gbOS86** 装进内置硬盘，和 Windows 11 双启动。  


> [!WARNING]
> - 分区操作有风险，重要数据请自行备份。
> - 这套方案在**一台**机器上验证通过，不构成对其他机型的保证！


> [!CAUTION]
> 
> - This project is at a very early experimental stage and does not yet have full English support. Developers who are interested are welcome to submit PRs.
> 
> ---
> 
> - 本项目处于非常早期的实验性阶段，尚未完全适配英语，欢迎有兴趣的开发者提交 PR。

---

## 快速开始

在您的现代 Windows 操作系统上：

1. 点击本仓库的 `Code` 按钮，它在 GitHub 网页中通常以绿色或蓝色高亮；  
2. 然后点击 `Download ZIP` 以下载仓库的全部内容；  
3. 解压您所下载的压缩包；  
4. **双击 `gbos86.cmd`**；

接下来，您就可以使用键盘访问菜单了！  
就这样:）

---

### 键盘菜单

```text
  ╔══════════════════════════════════════════════════╗
  ║        gbOS86 双系统安装 · HONOR MagicBook       ║
  ╚══════════════════════════════════════════════════╝

   当前状态：阶段 0/3  尚未安装
   建议操作：flash -> prep

   ── 推荐 ──────────────────────────────────────────
    [1]  一键全自动（中途只在必须重启时停下）

   ── 单步 ──────────────────────────────────────────
    [2]  体检（看磁盘 / ESP / 启动项详情）
    [3]  构建镜像
    [4]  写 U 盘（会清空 U 盘）
    ...
```

> [!TIP]
> - 菜单顶部实时显示你的阶段和下一步；
> - 无需记住流程，亦无状态文件可以记错，全部从磁盘现推。

---

## 辅助信息

### 在你装之前

```powershell
.\gbos86.ps1 backup     # 备份 ESP 与 BCD（强烈建议，可用 restore 回滚）
```

**回退**：开机 `F12` → `Windows Boot Manager`；或 `.\gbos86.ps1 restore`。

不想留痕？删 `p5` / `p6` 两个分区 + `ESP\EFI\gbos86\` 目录。`{bootmgr}` 的 path 别动（Grub2Win 在用）。

---

### 你需要做什么

**必须由你动手的只有三件事**，其余全自动：

| 步骤 | 为什么不能自动 | 你需要做什么 |
|---|---|---|
| 从 U 盘启动 | Windows 不能替固件改启动项 | 重启 → `F12` → 选 U 盘（UEFI） |
| 安装器选 Update | 安装器是另一个系统的 TUI，没有静默参数 | 看到 `Found an existing gbOS86 install` 时输入 `1` 回车 |
| 首次构建要有 WSL | 7.3 GB 下载 + 发行版安装 | 照提示装一次 Debian，之后不再需要 |

除了这三下，**分区、复制、校验、写引导、建启动项、切菜单全部由脚本完成**，重启后还会自己接着跑。

---

### 您应该知悉

1. **没有现成镜像：** 流传的 "Aluminium OS" 是泄露 GSI，装不了裸机；能装的是社区移植 gbOS86，必须自己从 Google recovery 镜像构建（`build` 那步）；
2. **Panther Lake + Arc B390 本项目为社区首次实测：** 我们能跑通靠的是固定版本固件 + 三处修复。**别人同型号也不保证成功**；
3. **第一次 live 验证过不了就停手：** 进不了桌面就 Windows 留着，别往下做；
4. **Ventoy 不能兼容**：实测失败。

---

### 故障排除

先看菜单顶部的阶段，或跑 `.\gbos86.ps1 status`，再对号入座：

| 现象 | 真相 | 怎么办 |
|---|---|---|
| 安装器报 `mount EFI failed` | 上游 bug：热改分区表后 `/dev` 节点没刷新。**分区已经建好了** | 重启，跑 `auto` 或 `prep`（自动切续装），选 `1) Update` |
| `Verifying ...` 像卡死 | 它不输出进度，只写 `install.log` | 另开窗口 `wc -l install.log` 看行数在涨，**别强制关机** |
| 系统无限重启 / 进不了桌面 | CRLF 污染：`patched/MANIFEST` 带 `\r`，5 个补丁全没打 | U 盘 `gbos/` 下所有文本转 LF（见详解第 4 节） |
| U 盘启动停在 BusyBox | 用 Ventoy 文件引导 raw img，此路不通 | 整盘 dd 写入（`flash` 就是这么做的） |
| 开机还是 8 秒 GRUB 菜单 | `grubx64.efi` 还是旧版 | `.\gbos86.ps1 menu` |
| 触控板 / 键盘不动 | ACPI 覆盖没生效 | 确认 `ESP\EFI\gbos86\acpi_override.cpio` 存在，`finish` 会放 |
| Grub2Win 菜单项消失 | 写进了 `usersection.cfg`，Apply 会清空它 | 用 Custom Code 方式写 `GoogleBookOS.cfg`，`menu` 会自动生成 |
| `git push` 报吊销检查失败 | schannel 的 CRYPT_E_NO_REVOCATION_CHECK | `GIT_SSL_NO_VERIFY=1 git push` |

---

## 技术细节

### 命令参数

#### 自动进行

```powershell
.\gbos86.ps1 auto
```

#### 其他参数

按当前阶段自己往下推：缺镜像就构建 → 写 U 盘 → 准备安装 → 停下要求你重启 → **重启后自动续跑** → 收尾 → 建菜单。

| 命令 | 做什么 | 管理员 |
|---|---|---|
| `.\gbos86.ps1` | 交互菜单 | 否 |
| `.\gbos86.ps1 status` | 体检，不写任何东西 | 否 |
| `.\gbos86.ps1 build` | 构建镜像（1–2 小时） | 否 |
| `.\gbos86.ps1 flash` | 写 U 盘 + 部署触控板修复引导 | 是 |
| `.\gbos86.ps1 prep` | 准备安装（首次 / 续装自动判断） | 是 |
| `.\gbos86.ps1 finish` | 收尾：ESP 引导 + 启动项 | 是 |
| `.\gbos86.ps1 menu` | 切到 Grub2Win 菜单 | 是 |

### 它到底会做什么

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

### 文档

| 文件 | 内容 |
|---|---|
| [docs/DETAILS.md](docs/DETAILS.md) | 完整详解：构建踩坑、编译指纹、每个坑的成因与证据 |
| [handoff-1.md](handoff-1.md) / [handoff-2.md](handoff-2.md) | 原始交接记录，遇到疑难先查这里 |
| [report.md](report.md) | 本机硬件详情 |
| [INSTALLATION-GUIDE.md](INSTALLATION-GUIDE.md) | 早期实验性描述，**已过时**（走 Ventoy 路线，实测失败），仅作历史 |
| [legacy/](legacy/) | 合并前的散装脚本，仅供对照，已被 `gbos86.ps1` 取代 |

---

### 许可

本项目以 **Apache License 2.0** 发布，全文见 [LICENSE](LICENSE)。

上游与参考：

- 移植项目 [`linuxkid473/gbos-x86`](https://github.com/linuxkid473/gbos-x86) —— 本仓库不分发其代码（`gbos-x86/` 已列入 `.gitignore`）
- 触控板/键盘修复参考 [`bexino/magicbook14_fixed`](https://github.com/bexino/magicbook14_fixed)（Apache-2.0）
- 已提 PR：[#164 指纹 27c6:6f94](https://github.com/linuxkid473/gbos-x86/pull/164) · [#165 触控板/键盘文档](https://github.com/linuxkid473/gbos-x86/pull/165)
- 待办：`usb/install.sh` dualboot 分支缺 `gp_rescan`（就是那个 `mount EFI failed`），还没提 PR
