# 详解：gbOS86 双系统安装实录

> 这是「为什么这么做」的完整版。想直接动手，看仓库根目录的 [README](../README.md) 跑 `gbos86.ps1`。
> 本文保留全部踩坑细节与证据，适合排查疑难或想搞懂原理的人。

> 目标机型：**HONOR MagicBook 14 2026（BCC-N / DMI M1070）** —— Intel Core Ultra X7 358H（**Panther Lake**）+ Arc B390（Xe3）核显 + 1 TB NVMe + Windows 11。  
> 结果：**Windows 分毫未损**，内置盘上多出一套可日常启动的 gbOS86，启动菜单由 **Grub2Win** 统一管理，触控板 / 键盘 / 指纹全部修通。  
> 这份文档写给「想在自己机器上复刻这套结果」的人。我们踩过的坑都写在里面了 —— 请把它们当成路标，而不是可选项。

---

## 0. 先读这一段：三个必须纠正的认知

这份 README 的价值有一半在「纠正错误前提」，别跳过。

1. **`Aluminium OS` ≠ 你能装的东西。**  
   XDA 上流传的 *Aluminium OS* 是一个泄露 GSI，至今 WIP（音画未修、无裸机镜像）。真正能落到 x86 裸机的是社区移植 **gbOS86**（GitHub: [`linuxkid473/gbos-x86`](https://github.com/linuxkid473/gbos-x86)）。本仓库的一切都围绕 gbOS86。
2. **gbOS86 没有成品 ISO。**  
   你必须自己从 Google 官方 recovery 镜像（约 7.3 GB）构建。构建脚本是项目自带的 `build.sh`，一次跑通约 1–2 小时（看网速）。构建产物是一个 **6.3 GB 的整盘 `.img`**，不是可挂载的 ISO。
3. **这颗 CPU 在社区支持的刀尖上。**  
   Panther Lake 在 gbOS86 官方硬件表里只有一台测试机（Framework 13 Pro / Ultra 5 325），状态是「Fix pending / 曾黑屏」。Arc B390（Xe3）**社区零实测**。我们能跑起来，靠的是构建脚本内置的 v35 固件（含 Panther Lake GuC）+ 本文档第 6 节的三处修复。**第 5 节的 live 验证绝不能跳过** —— 那一步不过，后面全是白干。

> 全程红线：**Windows 100% 安全**。任何「格式化 C 盘 / 清空整盘 / 关掉 BitLocker 不备份」的操作都不会出现在这里。

---

## 1. 实测状态

| 部件       | 硬件                              | 状态        | 备注                        |
| -------- | ------------------------------- | --------- | ------------------------- |
| 系统启动     | UEFI + GPT                      | ✅         | Secure Boot 必须关（GRUB 未签名） |
| 显卡       | Arc B390 (Xe3)                  | ✅         | 需 v35 固件，构建脚本已内置          |
| 触控板      | `CST3340:00 36B6:C001`（I2C HID） | ✅         | 需 SSDT29 ACPI 覆盖，见 §6.1   |
| 键盘       | i8042                           | ✅         | 需内核参数 `i8042.dumbkbd=1`   |
| 指纹       | Goodix `27c6:6f94`              | ✅         | 需改 gbos_fp 设备表，见 §6.3     |
| Wi-Fi    | Intel AX211                     | ✅         | 固件随系统                     |
| 声音       | Intel 智音技术                      | ✅         |                           |
| OTA 更新   | —                               | ⚠️ 未实测    | 会覆盖指纹修复，见 §10-16          |
| KernelSU | —                               | 🚫 已禁用用户态 | `KSU_MANAGER=0`           |

硬件详情见 [`report.md`](./report.md)。

---

## 2. 最终成果长什么样

### 2.1 磁盘布局（Disk 0，GPT，1 TB）

| # | 用途            | 大小       | 格式               | Windows 下           |
| - | ------------- | -------- | ---------------- | ------------------- |
| 1 | ESP（共享）       | 300 MB   | FAT32            | 无盘符，需 `mountvol` 访问 |
| 2 | MSR           | 16 MB    | —                | 隐藏                  |
| 3 | Windows C:    | 150 GB   | NTFS             | `C:`                |
| 4 | 数据 D:         | 653.6 GB | NTFS             | `D:`                |
| 5 | **GBOSSYS**   | 12 GiB   | FAT32            | 一般占 `E:`            |
| 6 | **GBOS_DATA** | 138 GiB  | ext4 `-O verity` | 不可见                 |

- ESP 里 `\EFI\Microsoft\` 是 Windows 的，**别碰**；`\EFI\gbos86\` 是我们的。
- 盘符会漂：新分区出现后内置 GBOSSYS 可能变 `E:`，U 盘插上又会抢别的字母。**脚本一律用卷标 / Volume GUID，禁止硬编码 `E:` / `F:`**。

### 2.2 启动链路（这是整套方案的骨架）

```
固件（第一启动项 = {bootmgr}）
  └─ {bootmgr}.path = \efi\grub2win\g2bootmgr\gnugrub.kernel64.efi   ← Grub2Win 已接管
       └─ Grub2Win 菜单（9 秒，默认「上次启动的系统」）
            ├─ [0] Windows 11                    → bootmgfw.efi
            └─ [1] GoogleBook OS（快捷键 g）
                  └─ chainloader \EFI\gbos86\grubx64.efi   ← 我们构建的 0 秒直进 GRUB
                       └─ linux \EFI\gbos86\BOOTX64.EFI i8042.dumbkbd=1
                          initrd \EFI\gbos86\acpi_override.cpio
                            └─ Android 桌面
```

**为什么分两层 GRUB？** 因为内核编译时**没有**开启 `ACPI_TABLE_OVERRIDE_VIA_BUILTIN_INITRD`，也没开 `CONFIG_EFIVAR_FS`：

- ACPI 覆盖必须靠**外部 initrd** 传入 → 必须有一个能传 `initrd` 的引导器；
- 内核 cmdline 是固定的，`i8042.dumbkbd=1` 只能靠引导器追加；
- 没有 efivarfs → 安装器**无法注册 UEFI 启动项**，所有启动项都只能在 Windows 侧用 `bcdedit` / Grub2Win 建。

于是 `grubx64.efi` 承担「传参 + 传 initrd」的脏活，Grub2Win 承担「多系统菜单」的门面活。内核留在 `BOOTX64.EFI`，**OTA 更新内核时不会覆盖我们的 `grubx64.efi`** —— 这是这个布局相对「GRUB 占 `BOOTX64.EFI`」方案的最大优势。

---

## 3. 准备工作

### 3.1 Windows 侧（约 10 分钟，必做）

以管理员打开 PowerShell / CMD。

```cmd
:: 1) 关闭快速启动（防止 NTFS 挂载损坏、网卡固件锁死）
reg add "HKLM\SYSTEM\CurrentControlSet\Control\Power" /v HiberbootEnabled /t REG_DWORD /d 0 /f

:: 2) 让 Windows 按 UTC 处理硬件时钟（双系统不差 8 小时）
reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f
```

> `RealTimeIsUniversal=1` 会让 Windows 时间**一次性跳 8 小时**，属正常。域环境请先斟酌。

```cmd
:: 3) 暂停 BitLocker（若开启）
manage-bde -status
manage-bde -protectors -disable C:
manage-bde -protectors -disable D:
```

**备份 ESP 与 BCD**（这是唯一的救命稻草，别省）：

```cmd
diskpart
  list disk
  select disk 0
  list partition          :: 找到 Type 为「系统」的 300MB 项，编号不一定是 1
  select partition 1
  assign letter=S
  exit

mkdir D:\EFI-BACKUP
xcopy S:\* D:\EFI-BACKUP\ /E /H /K /Y
bcdedit /export D:\EFI-BACKUP\BCD-backup
```

**关 Secure Boot**：重启连按 `F2` 进 BIOS（HONOR 消费本选项可能隐藏，可从「设置 → 恢复 → 高级启动 → UEFI 固件设置」进）→ `Secure Boot = Disabled`，`Boot Mode = UEFI`（不要 CSM）。

### 3.2 构建环境：WSL2 + podman

```powershell
# 管理员 PowerShell
wsl --install -d Debian          # 或 Ubuntu-24.04，两者都验证过
wsl --shutdown
mkdir D:\WSL
wsl --export Debian D:\WSL\debian.tar
wsl --unregister Debian
wsl --import Debian D:\WSL\Debian D:\WSL\debian.tar --version 2
```

> **一定要迁到 D 盘**。C 盘那点剩余空间撑不住 7.3 GB 镜像 + 6.3 GB 产物 + 构建中间文件。

```bash
wsl -d Debian
apt update && apt install -y git curl python3 xz-utils tar ca-certificates \
    podman clang lld gcc mtools cpio binutils file lz4 zstd erofs-utils \
    grub-efi-amd64-bin
```

> **Docker Hub 在国内大概率被墙。** 别浪费时间 debug `podman pull`：
>
> - busybox 从清华源 `busybox-static_*.deb` 解包；
> - 最后一步镜像组装改用本地工具（`mtools` / `sfdisk` / `mkfs.fat` / `mke2fs`），项目里对应 `assemble-local.sh`。

### 3.3 源码

```bash
cd /mnt/d
git clone https://github.com/linuxkid473/gbos-x86.git
cd gbos-x86 && git log -1 --oneline
```

> ⚠️ **CRLF 是本次事故的头号元凶。** Windows 上 `git clone`（`autocrlf=true`）会把所有文本转成 CRLF，拷进 U 盘后 `gbos/patched/MANIFEST` 带 `\r`，`hook.sh` 读到的补丁名变成 `libkm_compat.so\r` → `PATCH-STATUS 0 applied, 5 not applied` → keystore2 连续 4 次 SIGABRT → init 自动重启，你会以为是硬件不兼容。  
> **对策**：clone 后立刻 `git config core.autocrlf false`，或部署前对全部文本 `sed -i 's/\r$//'`（我们当时是把 U 盘里 995 个文本文件全转了一遍才进的桌面）。

---

## 4. 阶段 A：构建镜像

```bash
cd /mnt/d/gbos-x86
./build.sh --standard --dry-run     # 先看要下什么，零风险
./build.sh --standard -y            # 正式构建，1–2 小时，支持断点续传
ls -lh dist/*.img
sha256sum dist/*.img | tee dist/SHA256.txt
```

产物：`dist/gbOS86-YYYYMMDD.img`，约 6.3 GB，SHA256 形如 `ae442466…84f2`。

---

## 5. 阶段 B：写 U 盘 + live 验证（绝不能跳过）

### 5.1 整盘写入 —— 不用 Ventoy

```powershell
# 管理员 PowerShell；先确认 Disk 1 是你的 U 盘
Get-Disk
```

用 [Rufus](https://rufus.ie) / balenaEtcher **整盘写入**（DD 模式），或本仓库的 `write-usb.ps1`（会先校验镜像哈希，写完回读校验，不挂载、不 rescan）。

> ❌ **Ventoy 文件引导 raw GPT `.img` 死路一条。** 实测停在 stage0 的 BusyBox 应急 shell：Ventoy 用 GRUB loopback 读 img 里的 `BOOTX64.EFI`，交棒给内核后 img 不是块设备，stage0 的 `findfs LABEL=GBOS` 找不到分区。Memdisk 模式要求「启动后不再挂载镜像」，Linux vDisk 需要 guest 内跑 `vtoyboot` —— 都不适用。**只能整盘 dd。**

### 5.2 首次启动

重启 → `F12`（HONOR 启动菜单，无效试 `F9`/`Esc`）→ 选 U 盘的 UEFI 项 → 菜单选 **`1) Live from USB`**。

- ✅ 进到桌面（任务栏 + 图标）→ 继续 §6。
- ❌ 黑屏 / 重启循环 → 换 USB 2.0 口再试；仍不行，**到此为止**，你的机器不适合，Windows 保持原样。

诊断信息在 U 盘 `gbos/logs/boot-N/`：`hwdetect.txt`（设备与固件）、`stage0-dmesg.txt`、`kmsg.log`、`install.log`。发帖求助时带上这些。

### 5.3 live 盘上的 CRLF 修复（若要手工改 U 盘内容）

```bash
cd /mnt/f/gbos    # 卷标 GBOS 那个分区
find . -type f \( -name '*.sh' -o -name '*.cfg' -o -name 'MANIFEST' -o -name '*.txt' \) -exec sed -i 's/\r$//' {} +
```

---

## 6. 阶段 C：三处硬件修复

### 6.1 触控板 + 键盘（SSDT29 ACPI 覆盖）

**症状**：触控板完全不枚举；stage0 日志出现  
`AE_AML_INTERNAL ... Aborting method \_SB.GINF ... (SSDT:I2C_DEVT) while loading table`；键盘无响应。

**根因**：OEM 的 `SSDT29`（OEM ID `HONOR`，Table ID `I2C_DEVT`，rev 0x1000）在表加载期就执行了 module-level 的 `GNUM()` 方法，此时 ACPI 命名空间还没就绪。

**修法**：用 [`magicbook14_fixed`](./magicbook14_fixed)（Apache-2.0，作者即本机用户 `bexino`）提供的 `SSDT29.aml` —— 把 `GNUM()` 移进 `_INI`，并设 `TPTD[0]=0x03`。做成 ACPI 覆盖 initrd：

```
acpi_override.cpio
└─ kernel/firmware/acpi/SSDT29.aml
```

**验证证据**（真机 boot-2 / boot-3）：

- `hw.txt` 的 cmdline 含 `i8042.dumbkbd=1`
- `stage0-dmesg.txt` 有 `ACPI: Table Upgrade: override [SSDT- HONOR-I2C_DEVT]`
- `hwdetect.txt` 出现 `CST3340:00 36B6:C001 Touchpad`

> 内核侧要求：`CONFIG_ACPI_TABLE_UPGRADE=y`、`CONFIG_CMDLINE_BOOL=y`（`CMDLINE_OVERRIDE` 未设 → 引导器参数是**追加**）。构建脚本默认满足。

**引导器要求**：因为必须传 `initrd`，用 GRUB standalone 承载：

```bash
# 在 WSL 里（grub-efi-amd64-bin）
grub-mkstandalone -O x86_64-efi \
  --modules="part_gpt part_msdos fat exfat ntfs normal linux search search_fs_file search_label chain configfile" \
  --locales="" --themes="" --fonts="" \
  -o grubx64.efi \
  "boot/grub/grub.cfg=./grub-installed.cfg"
```

`grub-installed.cfg` 的核心内容：

```grub
set timeout=0
search --no-floppy --file --set=root /EFI/gbos86/acpi_override.cpio
linux /EFI/gbos86/BOOTX64.EFI i8042.dumbkbd=1
initrd /EFI/gbos86/acpi_override.cpio
boot
```

### 6.2 内核参数

`i8042.dumbkbd=1` 只能靠引导器追加（内核 cmdline 编译期固定）。处置方式同上 —— 写在 GRUB 的 `linux` 行里。

### 6.3 指纹（Goodix `27c6:6f94`）

**硬件**：`27c6:6f94`，`Goodix USB2.0 MISC`。与 Latitude 7320 的 `27c6:6384` 同属 Goodix MOC 协议（libfprint `goodixmoc` 同一张设备表），只是 PID 不在白名单里。

**改动**（上游 PR #164 已提交）：

| 文件 | 改动 |
|---|---|
| `fingerprint/goodix.h` | 加 `GOODIX_PID_MAJESTIC 0x6f94`；`goodix_probe_node()` 同时接受 `0x6384` / `0x6f94` |
| `fingerprint/gbos_fp.c` | 传感器描述动态化：`Goodix fingerprint sensor (27c6:%04x)` |
| `usb/hook.sh` | `gbos_goodix_fp()` 白名单支持 `6384` 和 `6f94` |
| `usb/hook.sh` | 新增 opt-in `--replace-foreign`（读 `gbos.cfg` 的 `FINGERPRINT_REPLACE_FOREIGN`） |
| `fingerprint/goodix_sim_test.c`、`tools/test_gbos_fp.sh` | 新用例与检查 |

**编译**（Docker Hub 不可用时的本地路线）：

```bash
cd /root/fpwork
CC=clang LD=ld.lld READELF=readelf HOSTCC=gcc \
LIB_DIR=/root/fpwork/libs OUTPUT=./gbos_fp \
LC_ALL=C sh build.sh
```

> 三个细节，缺一个就挂：
>
> - `/root/fpwork/libs` 里的 Android 库要用 `fsck.erofs --extract` 从 `lapis/parts/system_a.img` 和 runtime apex 里抽；
> - **必须 `LC_ALL=C`**，否则中文 `readelf` 输出「类型: DYN」过不了英文 grep；
> - 改 `fp_policy` 结构体后，**所有位置初始化（含 `goodix_sim_test.c`）都要补新字段**，否则 `-Werror=missing-field-initializers`。

**自测**：`GBOS_FP_TEST_PASS` / `GOODIX_PROTOCOL_TEST_PASS` / `GOODIX_SIM_TEST_PASS` / `FP_LOG_TEST_PASS`。

**部署**：把编好的 `gbos_fp`（约 53,632 字节）和改过的 `hook.sh` 放进 `gbos/` 目录，`gbos.cfg` 里设：

```ini
FINGERPRINT=1
FINGERPRINT_REPLACE_FOREIGN=1
```

> ⚠️ `FINGERPRINT_REPLACE_FOREIGN=1` 会**删除传感器里其它系统（Fedora fprintd / Windows Hello）的同一手指模板**。默认关闭。传感器里若留有外来模板，enroll 会触发 `check-duplicate` 失败 —— 这就是我们要开它的原因。开之前请确认用户接受。

### 6.4 KernelSU（可选关闭）

```ini
# gbos.cfg
KSU_MANAGER=0
```

效果：`usb/ksu/install.sh` 直接 `exit 0`，不装 manager APK、不装 `/data/adb/ksud`。内核 `CONFIG_KSU=y` 仍在但无用户态 daemon，等于空转。

> 彻底移除要重编内核（docker `gbos-kbuild` + 内核源码卷 + clang 工具链）。**不建议** —— 收益为零。

---

## 7. 阶段 D：装进内置硬盘

> 从这一步开始动分区。**先确认 §3.1 的 `D:\EFI-BACKUP` 存在。**

### 7.1 先压缩出空间

Windows `diskmgmt.msc` → 右键 **D 盘** → 压缩卷 → 输入 `150000`（约 150 GB）→ 压缩。  
得到**未分配空间**。**不要格式化、不要建简单卷** —— 安装器要的就是「未分配」。


### 7.2 第一次尝试：dualboot 分支

用 gbOS86 官方安装器 `usb/install.sh` 的 dualboot 流程（**不要**用那个会擦盘的 `Install` 菜单）。

1. 管理员运行 [`prep-install.ps1`](../legacy/prep-install.ps1)：
   - 往 U 盘 p1 写 `EFI/gbos86/BOOTX64.EFI` = **真内核**（关键！安装器按 `/EFI/gbos/` → `/EFI/gbos86/` → `/EFI/BOOT/BOOTX64.EFI` 顺序找 KERNEL，我们的 `EFI/BOOT/BOOTX64.EFI` 是 GRUB，不写这一份它就会把 GRUB 当内核复制过去）；
   - 把 `EFI/BOOT/BOOTX64.EFI` 换成安装版 GRUB（`gbos_install_confirm=yes`，5 秒自动进）；
   - 备份并改 `gbos.cfg`：`MODE=install` + `GBOS_INSTALL_MODE=dualboot` + `INSTALL_DISK=nvme0n1`。
2. 重启 → U 盘启动 → 安装器自动跑。

**大概率你会在这里撞上 `mount EFI failed: No such device or address`。**
这不是磁盘坏了，也不是你操作错了 —— 是上游 bug：`install.sh` 的 dualboot 分支在 `sfdisk --append` + `partx -u` 热改分区表后没有刷新 `/dev` 节点，旧 dev_t 失效。同文件的 `gp_rescan()` 就是干这个的，grow 分支在调，dualboot 分支漏了。

**此时分区已经建好并格式化（p5 / p6），现有分区一个都没动。**

### 7.3 续装：Update 分支

1. 重启（让 `/dev` 节点重建）。
2. 管理员运行 [`prep-update.ps1`](../legacy/prep-update.ps1)，补 Update 分支的两个前置条件：
   - 内置 ESP 里必须有 `EFI\gbos86\BOOTX64.EFI`（否则报 `not a gbOS86 EFI partition; nothing was changed`）；
   - Update 分支**不会自建** `gbos/metadata.img`，要提前放一个 64 MB ext4（label `GBOS_META`）到 `GBOSSYS\gbos\`。
3. 重启 → U 盘 → 安装器显示 `Found an existing gbOS86 install` → 选 **`1) Update`**。

> 🕳️ **最大的心理陷阱在这里**：`Verifying ...` 期间屏幕**不输出任何进度**，只往 `install.log` 追加 `ok ...`。5000+ 文件约 10–15 分钟。看起来像死机，实际在跑。我们就是在这里误判强制重启过一次。
> **正确姿势**：另开一个终端 `wc -l install.log`，看行数涨不涨。涨就是活着。

4. 事后在 Windows 侧做全量校验（我们当时的结果：**5357 个文件 / 4.65 GB，0 missing、0 bad**）：

```powershell
# 对比 U 盘 gbos/ 与内置 GBOSSYS\gbos\ 的 SHA256
```

### 7.4 收尾：post-install

管理员运行 [`post-install.ps1`](../legacy/post-install.ps1)：

1. 挂内置 ESP，写 `EFI\gbos86\grubx64.efi` + `EFI\gbos86\acpi_override.cpio`，确认内核在位；
2. `bcdedit /copy {bootmgr} /d "gbOS86 GRUB"` → 设 `device` / `path \EFI\gbos86\grubx64.efi` → `{fwbootmgr} displayorder ... /addfirst`；
3. **还原 U 盘 `gbos.cfg`**（取消 `MODE=install`）。

此时已经可以从内置盘启动 gbOS86 了。

---

## 8. 阶段 E：Grub2Win 统一菜单

### 8.1 安装 Grub2Win

[grub2win.com](https://grub2win.com) 下载，**右键 → 以管理员身份运行**，目标选 `C:`。
它会把 `{bootmgr}` 的 path 改成 `\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`。

> 所以固件第一项名字还叫 “Windows Boot Manager”，实际加载的是 Grub2Win。**别以为它被改坏了。**

### 8.2 加 gbOS86 菜单项 —— 只有一个正确姿势

Grub2Win → `Manage Boot Menu` → **`Add New Entry` → `Custom code`**，只填 **body**：

```grub
search --no-floppy --file --set=root /EFI/gbos86/grubx64.efi
chainloader /EFI/gbos86/grubx64.efi
```

存成 `C:\grub2\windata\customconfigs\GoogleBookOS.cfg`（可设 Hotkey `g`）。

> 🚫 **不要**在里面写 `menuentry "..." { ... }` —— Custom Code 只接受 body。
> 🚫 **更不要**往 `C:\grub2\userfiles\usersection.cfg` 里塞菜单项 —— 实测 Apply 后它会被清成 **0 字节**，你的条目人间蒸发。
> 🚫 不要长期手改 `C:\grub2\grub.cfg` —— 它由 Grub2Win 自动生成，Apply 就重写。

### 8.3 gbOS86 自己的 GRUB 改成 0 秒直进

```powershell
# 管理员
.\switch-to-grub2win.ps1     # 备份 grubx64.efi → grubx64.prev.efi，写入 0 秒版；顺带把 {bootmgr} 置顶
.\ensure-grub2win-first.ps1  # 只检查/设置固件第一项 = {bootmgr}，并打印顺序对照
```

判断 0 秒版是否生效：**在 Grub2Win 选 GoogleBook OS 后，如果还出现 8 秒倒计时/菜单，就是旧版；直接进系统就是新版。**

### 8.4 实测整条链路

```
开机 → Grub2Win 菜单（9 秒，第一项 Windows 11，第二项 GoogleBook OS / 按 g）
     → 选 GoogleBook OS → 无菜单直接进 Android
     → 检查触控板、键盘、指纹、Wi-Fi、声音
     → 重启进 Windows，确认 C:/D: 数据都在
```

---

## 9. 回退与救援

**任何时候出问题，先做这个**：开机 `F12` → 选 `Windows Boot Manager`（Grub2Win 入口，Windows 项在其菜单里）或 `gbOS86 GRUB`（绕过 Grub2Win 直进 Android）。

| 症状 | 处理 |
|---|---|
| 0 秒 GRUB 启动失败 | 挂 ESP，把 `EFI\gbos86\grubx64.prev.efi` 改回 `grubx64.efi` |
| Grub2Win 菜单坏了 | `bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst` |
| 想彻底移除 gbOS86 | 磁盘管理删 p5 / p6（**只删这两个**），ESP 删 `EFI\gbos86\`；**`{bootmgr}` 的 path 不要动**（Grub2Win 在用） |
| Windows 引导崩了 | 挂 S: → `xcopy D:\EFI-BACKUP\* S:\ /E /H /K /Y`；`bcdedit /import D:\EFI-BACKUP\BCD-backup` |
| 想恢复正常状态 | 恢复 Secure Boot / 快速启动 / BitLocker，反向执行 §3.1 |

---

## 10. 血泪坑清单（按杀伤力排序）

1. **CRLF 会让系统无限重启。** `patched/MANIFEST` 带 `\r` → 5 个补丁全不生效 → keystore2 崩 4 次 → init 重启。部署前全部转 LF。
2. **Ventoy 引导 raw GPT img 不可行。** 只能整盘 dd。
3. **`Verifying ...` 不输出进度 ≠ 卡死。** 看 `install.log` 行数，别强制关机。
4. **`mount EFI failed` 不是磁盘坏了。** 是 mdev 旧节点 bug，重启 + Update 分支即可续装。
5. **安装器的 KERNEL 搜索顺序**：`/EFI/gbos/` → `/EFI/gbos86/` → `/EFI/BOOT/BOOTX64.EFI`。U 盘 p1 的 `EFI/gbos86/BOOTX64.EFI` 必须是真内核，否则安装器把 GRUB 当内核搬过去。
6. **Update 分支不会建 `metadata.img`**，要提前放 64 MB ext4。
7. **内核没有 EFIVAR_FS** → 安装器不注册 NVRAM 启动项。启动项只能在 Windows 侧用 `bcdedit` / Grub2Win 建。
8. **ESP 没有盘符。** `diskpart assign letter` 对 ESP 常常无效（尤其可移动介质）。用管理员 `mountvol X: /s` 或 `\\?\Volume{GUID}\` + .NET File API。
9. **盘符会漂。** 别硬编码 `E:` / `F:`，用卷标。内置安装后 `E:` 属于内置 GBOSSYS，不是 U 盘。
10. **U 盘 `MODE=install` 是一次性危险状态。** 忘记还原 → 下次插 U 盘开机会直接进安装器。每次动过 U 盘都确认 `MODE=ask`。
11. **PowerShell 5.1 的中文 `.ps1` 必须带 UTF-8 BOM**，否则语法解析直接崩。写完用 `[System.Management.Automation.Language.Parser]::ParseFile` 验一遍。
12. **`wsl.exe -- bash -lc "含 $var 的命令"` 会吞变量。** 写成脚本文件再跑。
13. **`dd bs=1` 在 9p 挂载上慢到不可用。** 用 Python 切片或大 bs。
14. **Docker Hub / `docker run debian:trixie-slim` 拉不下来。** 换清华源 deb 解包 + 本地工具组装。
15. **`wsl --mount` 不能挂 Windows 正在用的系统盘。** 别试。
16. **OTA 会覆盖 `hook.sh` 与 `gbos_fp`** → 指纹修复丢失，每次大更新后要重新部署（或等 PR #164 合入）。内核更新写 `EFI/gbos86/BOOTX64.EFI`，**不会**覆盖 `grubx64.efi`；`gbos.cfg` 永远不在更新范围。安装后的系统没有 `system.manifest`，Updater 会报 Modified，首次更新点 `Install anyway`。
17. **`FINGERPRINT_REPLACE_FOREIGN=1` 会删掉其它系统的指纹模板**（同一根手指一起没）。默认关，用户同意才开。
18. **live U 盘的 `/data` 是 tmpfs**（每次启动重置，指纹要重录）；只有内置 `GBOS_DATA` 才持久。
19. **Git Bash 命令行参数过长会 `WinError 206`**（批量 checkout 上千文件）。用 `--pathspec-from-file`。
20. **不要 `git push` / `reset --hard` / `clean -fd`**，除非你自己清楚在做什么。

---

## 11. 仓库文件说明

> 以下脚本已合并进根目录的 `gbos86.ps1`（同名子命令），保留在 `legacy/` 仅供对照。

| 文件 | 作用 | 阶段 |
|---|---|---|
| `legacy/prep-install.ps1` | U 盘 p1 放真内核 + 安装版 GRUB；`gbos.cfg` 改 install 模式 | D.1 |
| `legacy/prep-update.ps1` | 内置 ESP 放内核；GBOSSYS 放 `metadata.img` + `logs` | D.2 |
| `legacy/post-install.ps1` | ESP 放 GRUB/acpi；`bcdedit` 建启动项；还原 U 盘 cfg | D.4 |
| `legacy/switch-to-grub2win.ps1` | 换 0 秒 GRUB（备份 prev）；`{bootmgr}` 置顶 | E.3 |
| `legacy/ensure-grub2win-first.ps1` | 只检查/设置固件第一项，打印顺序对照 | E.3 |
| `legacy/write-usb.ps1` | 整盘写镜像到 U 盘（哈希校验 + 回读校验） | B.1 |
| `legacy/install-usb-grub.ps1` | 给 U 盘 p1 装 GRUB（`\\?\Volume{GUID}\` 路径绕过盘符） | C.1 |
| `magicbook14_fixed/` | 触控板 SSDT29 / 键盘参数 / libfprint 参考（Apache-2.0） | C.1 |
| `gbos-x86/` | 上游源码副本 | A |
| `handoff-1.md` / `handoff-2.md` | 原始交接记录（细节最多，遇到疑难先查这里） | — |
| `report.md` | 本机硬件详情 | — |
| `INSTALLATION-GUIDE.md` | **早期教程，已过时**（走 Ventoy + live 流程），仅作历史参考 | — |

### 使用前必改的路径

脚本里的路径是为了本机（用户 `HUAWEI`）写死的。换机器时按下表替换，**别直接跑**：

| 脚本里的写法 | 换成 |
|---|---|
| `D:\gbos-x86` | 你的构建树根目录 |
| `E:\gbos` | 内置 GBOSSYS 的实际盘符 / 卷标 |
| `C:\Users\HUAWEI\...` | 你的脚本所在目录 |
| `33551360` / `3600384` / `67108864` | 这些是**文件大小校验值**，换内核版本后会变，按实际值改或去掉校验 |

---

## 12. 已提交上游

- **PR #164** — `fp-goodix-6f94`：Goodix `27c6:6f94` 支持 + opt-in `--replace-foreign`
  <https://github.com/linuxkid473/gbos-x86/pull/164>
- **PR #165** — `magicbook14-touchpad-keyboard`：触控板 / 键盘文档 + `docs/honor-magicbook14-2026/`（SSDT29.aml、grub.cfg、build-bootfix.sh）
  <https://github.com/linuxkid473/gbos-x86/pull/165>

两个均 OPEN / MERGEABLE，内容全英文（上游要求）。

**尚未提交的修复（欢迎接手）**：`usb/install.sh` dualboot 分支缺 `gp_rescan`。
修法：在 dualboot 分支 `partx -u $TD ...` 之后调用 `gp_rescan $TD`（或 `rm -f /dev/${T}p[0-9]*; mdev -s`）。证据见 §7.2。

---

## 13. 免责与致谢

- 本方案在**一台** HONOR MagicBook 14 2026 上验证通过。同型号不代表必然成功，不同机型请把 §5 的 live 验证当成硬门槛。
- 分区操作有数据风险。**备份 ESP / BCD 是底线，重要数据自己另外备份。**
- 感谢 [`linuxkid473/gbos-x86`](https://github.com/linuxkid473/gbos-x86) 的移植工作，以及 [`bexino/magicbook14_fixed`](https://github.com/bexino/magicbook14_fixed)（Apache-2.0）的 SSDT 修复。

> 最后一句：**如果谁说「Everything works perfectly」，请先用 §8.4 实测复核一遍，别只凭口头结论收工。** 我们就是这么被骗过一次的。
