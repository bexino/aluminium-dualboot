# handoff-1.md — gbOS86 / Aluminium OS 双系统安装交接

> 给一个完全没有上下文的新会话。先读完本文件，再动任何命令。
> 目标机器：HONOR MagicBook 14 2026（BCC-N, M1070），Intel Core Ultra X7 358H（Panther Lake）+ Arc B390 核显，1TB NVMe（YMTC PC41Q-1TB-B），Windows 11。
> 原始诉求：在 Windows 旁边装 gbOS86（用户文档里叫 Aluminium OS，实际能落地的 x86 移植是 `linuxkid473/gbos-x86`），双启动，**确保 Windows 安全**。

---

## 1. 我们在做什么任务

把 gbOS86 以**非破坏性双启动**方式安装到内置 NVMe 末尾的 150 GiB 未分配空间：

- 新增两个分区：`GBOSSYS` 12 GiB（FAT32，系统文件）、`GBOS_DATA` 约 138 GiB（ext4，Android `/data`）；
- 内核放共享 ESP：`\EFI\gbos86\BOOTX64.EFI`；
- 双启动菜单用 **Grub2Win**（用户明确指定），gbOS86 自己的 GRUB 改为 **0 秒直进**；
- 现有 Windows 分区一个都不动；所有操作都可回退。

顺带完成的修复：触控板/键盘（SSDT29 ACPI 覆盖 + `i8042.dumbkbd=1`）、指纹（Goodix `27c6:6f94`）、KernelSU 用户态关闭。

---

## 2. 当前机器事实（先复核，不要凭记忆）

### 磁盘 / 分区（Disk 0，GPT）

| # | 用途 | 大小 | 备注 |
|---|---|---|---|
| 1 | ESP（Windows） | 300 MB | `\EFI\Microsoft\Boot\bootmgfw.efi`，同时放 gbOS86 的 `\EFI\gbos86\` |
| 2 | MSR | 16 MB | |
| 3 | C: 系统 | 150 GB | BitLocker 状态未确认；Secure Boot 当前是关的（否则未签名 GRUB 起不来） |
| 4 | D: 软件 | 653.6 GB | |
| 5 | GBOSSYS | 12 GiB | FAT32，卷标 `GBOSSYS`，Windows 下出现过 **E:** |
| 6 | GBOS_DATA | 138 GiB | ext4 `-O verity`，卷标 `GBOS_DATA`，Windows 不识别 |

> 盘符会漂：新分区出现后内置 `GBOSSYS` 变 E:，U 盘 `GBOS` 变 F:。**脚本一律用卷标 / Volume GUID，不要硬编码 E:/F:**。

### U 盘（Sandisk 57.3 GB，Disk 1）

已不是 Ventoy，已整盘写过 gbOS86 standard 镜像并被我们改造：

- p1（256 MB FAT32，无盘符）：
  - `EFI/BOOT/BOOTX64.EFI` = **安装用 GRUB**（带 `gbos_install_confirm=yes`，5 秒默认）
  - `EFI/BOOT/GBOSKRN.EFI` = 真内核（33,551,360 字节）
  - `EFI/BOOT/acpi_override.cpio` = SSDT29 覆盖 initrd
  - `EFI/gbos86/BOOTX64.EFI` = 真内核（给安装器 KERNEL 搜索用，必须存在）
- p2（6 GB FAT32，label `GBOS`）：
  - `gbos/` = 完整可运行系统（LF 行尾、指纹修复、`KSU_MANAGER=0`、`FINGERPRINT=1`、`FINGERPRINT_REPLACE_FOREIGN=1`）
  - `gbos/installer/` = 安装器工具（sfdisk/mkfs.fat/mke2fs/e2fsck/efibootmgr 等）
  - `gbos/logs/boot-N/` = 历史日志（boot-1…boot-8 是排查证据）

**关键：U 盘的 `gbos/gbos.cfg` 必须是 `MODE=ask`**（post-install 正常跑过会从 `fix/backup-install/gbos.cfg.before-install` 还原）。如果还是 `MODE=install`，插 U 盘开机会自动跑安装器——先改回 `ask`。

---

## 3. 已经完成了什么

### A. 调研与事实纠正
- 用户原始文档把 `Aluminium OS`（泄露 GSI，WIP、无裸机镜像）和 `gbOS86`（社区 x86 移植）混成一个。真正可安装的是 **gbOS86**。
- 教程在 `D:\Personal\Documents\antigravity\Aluminium\INSTALLATION-GUIDE.md`（部分内容已过时，见第 5 节）。

### B. 镜像构建（WSL2 Debian，podman）
- 仓库：`D:\gbos-x86`（从 GitHub 克隆，后做构建与本地修改；`D:\gbos-pr` 是给上游 PR 用的干净 fork clone）。
- 构建产物：`D:\gbos-x86\dist\gbOS86-20261217.img`（6.3 GB，SHA256 `ae442466…84f2`，已写 U 盘并被后续改造覆盖）。
- 7.3 GB Google recovery.zip、内核 modules、v35 固件（含 Panther Lake GuC）等依赖已下载在 `D:\gbos-x86\lapis\` / `build\dl\`。
- 构建时踩过的坑见第 6 节。

### C. U 盘 live 成功 + 关键修复
1. **CRLF 灾难**：Windows 克隆的仓库是 CRLF，拷进 U 盘后 `gbos/patched/MANIFEST` 带 `\r`，`hook.sh` 读到的补丁文件名变成 `libkm_compat.so\r` → `PATCH-STATUS 0 applied, 5 not applied` → keystore2 无软件 KeyMint，4 次 SIGABRT 后 init 重启。**修复：在 U 盘 `gbos/` 下把 995 个 CRLF 文本全转 LF**，系统进桌面。
2. **触控板/键盘**：参照 `bexino/magicbook14_fixed`。`SSDT29`（OEM `HONOR` / Table ID `I2C_DEVT`）覆盖 + 内核参数 `i8042.dumbkbd=1`。在 U 盘 p1 放 GRUB standalone（`grub-mkstandalone`），原内核改名 `GBOSKRN.EFI`，加 `acpi_override.cpio`。QEMU + OVMF 验证过：`hw.txt` cmdline 有 `i8042.dumbkbd=1`，dmesg 有 `ACPI: Table Upgrade: install [SSDT- HONOR-I2C_DEVT]`。
3. **指纹**：设备是 Goodix `27c6:6f94`（`Goodix USB2.0 MISC`），与 gbos_fp 支持的 `27c6:6384` 同属 goodixmoc 协议（bexino 的 libfprint 补丁只是加设备表条目）。
   - 改 `fingerprint/goodix.h`：加 `GOODIX_PID_MAJESTIC 0x6f94`，`goodix_probe_node` 接受两个 PID；
   - 改 `fingerprint/gbos_fp.c`：传感器描述动态化；
   - 改 `usb/hook.sh`：`gbos_goodix_fp` 白名单 `6384|6f94`；
   - 用 WSL Debian 的 clang/lld + 从 `lapis/parts/system_a.img` 提取的 Android 库重编 `gbos_fp`（**必须 `LC_ALL=C`**，否则中文 `readelf` 的「类型: DYN」过不了英文 grep）；自测 `GOODIX_PROTOCOL_TEST_PASS` / `GOODIX_SIM_TEST_PASS` / `FP_LOG_TEST_PASS`；
   - 真机 enroll 因传感器里有 Fedora/HONOR 旧模板触发 `check-duplicate`，后来又加了 `FINGERPRINT_REPLACE_FOREIGN=1`（`--replace-foreign`）解决；
   - 已部署到 U 盘并验证可用。
4. **上游 PR**（用户账号 `bexino`，gh CLI 已登录）：
   - PR #164：指纹 27c6:6f94 + opt-in `--replace-foreign`（分支 `fp-goodix-6f94`）；
   - PR #165：触控板/键盘文档（分支 `magicbook14-touchpad-keyboard`）；
   - 两个都 OPEN / MERGEABLE；PR 内容已按要求全部英文；`git` 需 `GIT_SSL_NO_VERIFY=1`（schannel 吊销检查问题）。
5. **KernelSU**：`gbos.cfg` 设 `KSU_MANAGER=0`，`usb/ksu/install.sh` 开头直接 `exit 0`——不装 manager APK，也不装 `/data/adb/ksud`。内核 `CONFIG_KSU=y` 仍在，但无用户态 daemon，等于空转。彻底移除需重编内核（不划算，用户接受保留）。

### D. 安装到内置硬盘（已完成，且已校验）
采用的是 **gbOS86 自带 `usb/install.sh` 的 dualboot（Update）流程**，不是手写分区：

1. `prep-install.ps1`（管理员）：
   - 往 U 盘 p1 写：`EFI/gbos86/BOOTX64.EFI` = 真内核（**必须**，否则安装器会拿 `EFI/BOOT/BOOTX64.EFI` 那个 GRUB 当内核）；
   - 把 U 盘 p1 `EFI/BOOT/BOOTX64.EFI` 换成安装版 GRUB（`gbos_install_confirm=yes`）；
   - 备份并修改 `E:\gbos\gbos.cfg`：`MODE=install` + 追加 `GBOS_INSTALL_MODE=dualboot`、`INSTALL_DISK=nvme0n1`。
2. 第一次启动安装：创建并格式化 p5/p6 成功，但 **`mount EFI failed: No such device or address`** 中止（原因见第 6 节坑 #7）。**没有损坏任何现有分区**。
3. `prep-update.ps1`（管理员）：
   - **mountvol X: /s** 挂内置 ESP，写 `EFI\gbos86\BOOTX64.EFI` = 真内核（满足 Update 分支前置检查）；
   - 往 `GBOSSYS\gbos\` 放 `metadata.img`（64 MB ext4，label `GBOS_META`；Update 分支不会自建）并建 `gbos\logs`。
4. 重启 → U 盘 → 安装器显示 “Found an existing gbOS86 install” → 选 **1) Update** → 复制+校验。
   - 用户以为 `Verifying ...` 卡死强制重启；实际上屏幕不输出、只往 `install.log` 写 `ok ...`，15 分钟已验 4291/5325 个文件（firmware 4259/4264），还差 modules 等约 1000 个小文件。
   - **事后在 Windows 侧做了全量 SHA256 对比：5357 个文件、4.65 GB，0 missing、0 bad。安装实际完成。**
5. `post-install.ps1`（管理员）：
   - 挂 ESP，放 `EFI\gbos86\grubx64.efi`（8 秒菜单版 GRUB）+ `EFI\gbos86\acpi_override.cpio`，确认内核在位；
   - `bcdedit /copy {bootmgr} /d "gbOS86 GRUB"` → 设 `device partition=X:`、`path \EFI\gbos86\grubx64.efi` → `bcdedit /set {fwbootmgr} displayorder {guid} /addfirst`；
   - 还原 U 盘 `gbos.cfg`；
   - 之后用户确认 “GRUB 是好使的”，gbOS86 已能从内置盘启动。

### E. 切换到 Grub2Win（进行中，接近完成）
- **Grub2Win 早已安装**：`C:\grub2`，版本信息 `3.0.5.6`，安装时把 `{bootmgr}` 的 path 改成 `\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`（即固件第一项名字仍是 “Windows Boot Manager”，实际加载 Grub2Win）。
- 已构建 0 秒直进 GRUB：`D:\gbos-x86\fix\esp\grubx64-0s.efi`（配置 `D:\gbos-x86\fix\grub-installed-0s.cfg`：`set timeout=0`，`search --file /EFI/gbos86/acpi_override.cpio`，`linux /EFI/gbos86/BOOTX64.EFI i8042.dumbkbd=1` + `initrd /EFI/gbos86/acpi_override.cpio`）。
- 管理员脚本：
  - `switch-to-grub2win.ps1`：挂 ESP，备份旧 `grubx64.efi` → `grubx64.prev.efi`，写 0 秒版；`bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst`；打印固件顺序。
  - `ensure-grub2win-first.ps1`：只检查/设置 `{bootmgr}` 第一，并打印修改前后的 `displayorder` 与条目名对照。
- **用户已在 Grub2Win 里自行创建了正确条目**（这是当前生效的配置）：
  - 文件：`C:\grub2\windata\customconfigs\GoogleBookOS.cfg`
  - 内容（body-only，**没有 menuentry 行**，放在 “Add New Entry → Custom code” 里）：
    ```grub
    search --no-floppy --file --set=root /EFI/gbos86/grubx64.efi
    chainloader /EFI/gbos86/grubx64.efi
    ```
  - 生成的 `C:\grub2\grub.cfg`（2026-12-18 21:17 重新生成，6 个条目）：
    - 0 `Windows 11`（默认 “Last Booted OS”，timeout 9 秒）
    - 1 `GoogleBook OS`（Hotkey=g，custom code → chainload 我们的 grubx64.efi）
    - 2–5 工具项（Boot Info / Shutdown / Reboot / Firmware）
  - 注意：`C:\grub2\userfiles\usersection.cfg` 现在是 **0 字节**（先前我们写入的内容在 Grub2Win 重新生成时被清掉了）。**不要再用 User Section 放 menuentry**；用上面的 Custom Code 条目方式才是稳的。

---

## 4. 当前卡在哪 / 未确认项

1. **0 秒版 `grubx64.efi` 是否已经写到内置 ESP？** 不确定 `switch-to-grub2win.ps1` 是否已经运行。如果没运行，现在 ESP 里的 `grubx64.efi` 还是 8 秒菜单版——Grub2Win 的 “GoogleBook OS” 条目会先显示 8 秒 GRUB 菜单（这不是用户想要的 0 秒直进）。
2. **Grub2Win 是否已是固件第一启动项？** 用户口头问过“确保 GRAB2WIN 是第一启动项吗”，但没有看到 `ensure-grub2win-first.ps1` 的输出。
3. **Grub2Win 菜单 → GoogleBook OS → 0 秒 GRUB → Android 这条完整链路尚未实测确认。**
4. `usersection.cfg` 被清空不是问题（不再使用它），但别再往里面塞 menuentry（会被再清）。
5. 上游 `install.sh` dualboot 分支的设备节点 bug **尚未提交 issue/PR**（详细见第 5、6 节）。
6. 系统 OTA 未测试；注意事项见第 5 节。

---

## 5. 下一步计划（按顺序）

### 第 1 步：确认 / 设置 Grub2Win 第一启动项（管理员 PowerShell）
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\ensure-grub2win-first.ps1"
```
期望：`displayorder` 第一行是 `{bootmgr}`，条目名对照里 `{bootmgr}` = `Grub2Win EFI - 64 Bit`。
（`{bootmgr}` 的 `path` 应为 `\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`。）

### 第 2 步：把 gbOS86 的 GRUB 换成 0 秒版
如果第 1 步的输出提示 `grubx64.efi` 还是旧的（或不确定），运行：
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\switch-to-grub2win.ps1"
```
它会自动备份旧文件为 `EFI\gbos86\grubx64.prev.efi`，并把 `{bootmgr}` 放回第一。
> 判断 0 秒版是否已生效：正常启动时若在 Grub2Win 选 GoogleBook OS 后还出现 8 秒倒计时/菜单，就是旧版；直接进系统就是新版。

### 第 3 步：重启实测整条链路
- 开机 → 应出现 **Grub2Win 菜单**（9 秒，第一项 Windows 11，第二项 `GoogleBook OS` 或按 `g`）
- 选 GoogleBook OS → **0 秒 GRUB（无菜单）** → 进入 gbOS86
- 进系统后检查：触控板、键盘、指纹、Wi-Fi、声音
- 再重启进 Windows，确认 Windows 正常、C:/D: 数据都在

### 第 4 步：回退方案（出问题先做这个）
- 开机 **F12**：
  - 选 `Windows Boot Manager` 进 Windows（Grub2Win 的第一入口，但 Windows 项也在其菜单里）；
  - 选 `gbOS86 GRUB` 可绕过 Grub2Win 直进 gbOS86。
- 若 0 秒 GRUB 启动失败：管理员挂 ESP，把 `EFI\gbos86\grubx64.prev.efi` 改回 `grubx64.efi`。
- 若 Grub2Win 菜单坏了：`bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst` 仍可，或在 F12 选 Windows Boot Manager。
- 彻底移除 gbOS86：Windows 磁盘管理删除 p5/p6（**只删这两个**），并从 ESP 删 `EFI\gbos86\`；`{bootmgr}` path 不要乱动（Grub2Win 在用）。

### 第 5 步（可选但建议）：把安装器 bug 报上游
`usb/install.sh` 的 dualboot 分支在 `sfdisk --append` + `partx -u $TD` 后没有刷新 `/dev` 节点，导致 `mount EFI failed: No such device or address`。同文件 `gp_rescan()`（190-194 行）就是干这个的，grow 分支都在用，dualboot 分支漏了。
- 建议单独开一个英文 PR（不要塞进 #164/#165）：在 dualboot 分支 `partx -u $TD ...` 之后调用 `gp_rescan $TD`（或 `rm -f /dev/${T}p[0-9]*; mdev -s`）。
- 证据：我们的屏幕报错 + 重启后同一 p1 立即正常（安装器 Update 分支能读取 ESP）；上游最新 main `68f7b82` 仍未修。

### 第 6 步：OTA（以后再说，先别碰）
- 安装后的系统没有 `system.manifest`（不是官方发布 set），Updater 会报 Modified；首次更新点 “Install anyway”，它会全量安装并写入新的 manifest，之后检查才精确。
- **更新会覆盖 `hook.sh` 与 `gbos_fp`** → 指纹 6f94 修复丢失；每次大更新后需要重新部署，或等上游合入 PR #164。
- 内核更新写入 `EFI/gbos86/BOOTX64.EFI`，**不会覆盖我们的 `grubx64.efi`**（GRUB 在另一个文件名），所以触控板 ACPI/`i8042.dumbkbd=1` 仍在——这一点比把 GRUB 放 `BOOTX64.EFI` 的方案好。
- `gbos.cfg` 永远不在更新范围内（`KSU_MANAGER=0`、`FINGERPRINT_REPLACE_FOREIGN=1` 会保留）。
- GBOSSYS 12 GiB 足够普通更新；带新 Google build 的 `super.img`（~3.8 GB）需要空间，注意先清理 logs。

---

## 6. 绝对不要再踩的坑

1. **不要用 Ventoy 文件方式引导 raw GPT 整盘 `.img`。** 它能显示出菜单，但运行内核后 img 不是带分区表的块设备，stage0 `findfs LABEL=GBOS` 失败 → BusyBox shell。必须整盘 dd（或像现在这样用官方安装器）。
2. **不要用 Windows 克隆出来的 CRLF 文本直接部署到 gbOS86。** `patched/MANIFEST` 带 `\r` 会让 5 个关键补丁全部不生效（`PATCH-STATUS 0 applied, 5 not applied`），`keystore2` 因 `HARDWARE_TYPE_UNAVAILABLE` 崩溃 4 次 → 自动重启。部署前 `sed -i 's/\r$//'` 全部文本，或用 LF 的构建产物。
3. **Docker Hub 在这台机器被墙。** `docker run debian:trixie-slim` 拉不下来 → busybox 从清华 `busybox-static_*.deb` 解包；`make_gbos86_image.sh` 最后的 alpine 组装改为本地工具（`mtools`/`sfdisk`/`mkfs.fat`/`mke2fs`）手动执行。
4. **`wsl --mount` 不能挂 Windows 正在用的系统盘**（“disk is in use”），别浪费时间去试 raw NVMe。
5. **安装器的 KERNEL 搜索顺序**是 `/EFI/gbos/…` → `/EFI/gbos86/…` → `/EFI/BOOT/BOOTX64.EFI` → …。我们的 U 盘 `EFI/BOOT/BOOTX64.EFI` 是 GRUB，**必须**在 U 盘 p1 的 `EFI/gbos86/BOOTX64.EFI` 放真内核，否则安装器会把 GRUB 当内核复制过去。
6. **Update 分支的前置条件**：ESP 必须已有 `EFI\gbos86\BOOTX64.EFI`，否则报 `not a gbOS86 EFI partition; nothing was changed`；它**不会创建** `gbos/metadata.img`，必须提前放好 64MB ext4（`prep-update.ps1` 已做）。
7. **`install.sh` dualboot 分支的 mdev 旧节点 bug**：`sfdisk --no-reread --append` + `partx -u` 后内核重读分区表，`/dev/nvme0n1p1` 的 dev_t 变了而 mdev 不修旧节点 → `mount EFI failed: No such device or address`。**这不是磁盘坏了**：重启后同一分区可正常挂载；重跑安装器选 Update 即可继续（或按第 5 步修上游）。
8. **`Verifying ...` 在屏幕上不输出任何进度**，只往 `F:\gbos\logs\boot-N\install.log` 追加 `ok ...`——看起来像卡死，实际可能还在跑（5000+ 文件约 10–15 分钟）。**不要强制重启**，先 `wc -l install.log` 看行数是否在涨。我们就是在这里白等/误判过一次。
9. **安装器的 efivarfs 不可用**（内核 `CONFIG_EFIVAR_FS is not set`）→ 它不会注册 UEFI NVRAM 启动项，报 `efivarfs not supported ... skipping NVRAM registration`。必须用 Windows 侧 `bcdedit` 或 Grub2Win 来建启动项。
10. **Grub2Win 的 “Custom Code” 不能包含 `menuentry` 语句**。整条菜单项放 “User Section” 会被 Apply 清掉（我们实测 `usersection.cfg` 变成 0 字节）；**正确做法**是 “Add New Entry → Custom code”，只填 body：
    ```grub
    search --no-floppy --file --set=root /EFI/gbos86/grubx64.efi
    chainloader /EFI/gbos86/grubx64.efi
    ```
    它会被存到 `C:\grub2\windata\customconfigs\GoogleBookOS.cfg`，Apply 后仍然存在。
11. **Grub2Win 会接管 `{bootmgr}` 的 path**（改成 `\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`）。所以固件启动顺序第一项显示 “Windows Boot Manager”，实际是 Grub2Win；不要以为它被改坏了。
12. **盘符会漂**：内置 GBOSSYS 可能占 E:，U 盘 GBOS 可能占 F:。脚本用卷标或 `\\?\Volume{GUID}\`；不要写死 E:。
13. **PowerShell 5.1 带中文的 `.ps1` 必须加 UTF-8 BOM**，否则解析报错。所有脚本写完都用 `[System.Management.Automation.Language.Parser]::ParseFile` 检查，并用 python 加 BOM。
14. **`wsl.exe ... bash -lc "<含 $var 的字符串>"` 会吞掉变量**（`$P1` 变空），用脚本文件或字面路径。
15. **`dd bs=1` 在 9p 文件系统上慢到不可用**；用 python 切片。
16. **ESP 写入用 `\\?\Volume{GUID}\` 路径或 `mountvol X: /s`**；`diskpart assign letter` 对可移动盘 ESP 不一定生效（Z: 挂不出来）。`[IO.File]::Copy` 可用；`GetFileSystemEntries` 需要管理员。
17. **U 盘 `gbos.cfg` 的 `MODE=install` 是一次性危险状态**：忘记还原的话，下次插 U 盘开机会直接进安装器（可能误操作）。post-install 会从 `fix\backup-install\gbos.cfg.before-install` 还原；每次动过 U 盘后确认 `MODE=ask`。
18. **指纹替换外模板的副作用**：`FINGERPRINT_REPLACE_FOREIGN=1` 会删除传感器里 Fedora/Windows Hello 等其它系统的旧模板（同一根手指的录入会一起没）。默认值是关；用户同意后才开。
19. **KernelSU 不要试图“顺手删掉”**：内核 `CONFIG_KSU=y` 要重编内核（docker `gbos-kbuild` + 内核源码卷 + clang 工具链）；用户态 `KSU_MANAGER=0` 已经让它彻底空转，不值得。
20. **不要动 `{bootmgr}` 的 path**（Grub2Win 的接管点）；不要手动改 `C:\grub2\grub.cfg` 后忘记它会被 Apply 重写——自定义内容放 `windata\customconfigs\*.cfg`。

---

## 7. 关键文件 / 脚本清单

### 工作区（`C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\`）
| 文件 | 用途 | 状态 |
|---|---|---|
| `prep-install.ps1` | 首次安装准备（U 盘 p1 内核+安装 GRUB；改 gbos.cfg 为 install） | 已用 |
| `prep-update.ps1` | 续装准备（ESP 内核 + GBOSSYS metadata.img） | 已用 |
| `post-install.ps1` | 安装后收尾（ESP GRUB/acpi、bcdedit 启动项、还原 U 盘 cfg） | 已用 |
| `switch-to-grub2win.ps1` | 换 0 秒 grubx64.efi + Grub2Win 置顶 | **待确认是否已运行** |
| `ensure-grub2win-first.ps1` | 只检查/设置 `{bootmgr}` 第一，打印顺序 | 待运行 |
| `write-usb.ps1` | 整盘写镜像到 U 盘（历史） | 已用 |
| `install-usb-grub.ps1` | 早期给 U 盘 p1 装 GRUB（历史） | 已用 |

### `D:\gbos-x86\fix\`
| 文件 | 说明 |
|---|---|
| `GBOSKRN.EFI` | 真内核（33,551,360，SHA256 `23e20a09…5142`） |
| `acpi_override.cpio` | SSDT29 ACPI 覆盖 initrd（`da457333…`） |
| `metadata.img` | 64MB ext4，label `GBOS_META` |
| `esp\grubx64-0s.efi` | 0 秒直进 GRUB（`4c19e70b…`） |
| `esp\grubx64.efi` | 8 秒菜单版 GRUB（旧） |
| `esp\usb-bootx64-install.efi` | U 盘安装版 GRUB（带 confirm） |
| `grub-installed-0s.cfg` / `grub-installed.cfg` / `grub-usb-install.cfg` | 对应配置 |
| `backup-install\gbos.cfg.before-install` | U 盘 `gbos.cfg` 原始备份（`MODE=ask`，30067 字节） |
| `backup-fp-orig\` | 指纹 HAL / hook 原始备份 |
| `esp\` 构建脚本：`build_grub_0s.sh`、`build_grubs.sh`、`mk_metadata.sh` | 在 WSL 里跑 |

### 系统 / 引导
| 路径 | 说明 |
|---|---|
| ESP `\EFI\gbos86\BOOTX64.EFI` | gbOS86 内核（OTA 内核更新会换它） |
| ESP `\EFI\gbos86\grubx64.efi` | 我们的 GRUB（当前应为 0 秒版；旧版备份 `grubx64.prev.efi`） |
| ESP `\EFI\gbos86\acpi_override.cpio` | ACPI 覆盖 initrd |
| `C:\grub2\windata\customconfigs\GoogleBookOS.cfg` | Grub2Win 的 gbOS86 条目（body-only custom code） |
| `C:\grub2\grub.cfg` | Grub2Win 自动生成（6 项，默认 Last Booted OS，9 秒） |
| `C:\grub2\userfiles\usersection.cfg` | 0 字节，**别用** |

### 已安装系统（GBOSSYS，Windows 下 E:）
- `gbos\gbos.cfg`：`MODE=boot`、`KSU_MANAGER=0`、`FINGERPRINT=1`、`FINGERPRINT_REPLACE_FOREIGN=1`（也残留 `GBOS_INSTALL_MODE=dualboot`、`INSTALL_DISK=nvme0n1`，无害）；
- `gbos\metadata.img`（64MB ext4）、`gbos\logs\`；
- `gbos\hook.sh`、`gbos_fp` 等：与 U 盘一致（指纹修复在内）；
- 全量校验：5357 文件 / 4.65GB，SHA256 与 U 盘源 **0 差异**。

---

## 8. 上游仓库 / PR 信息

- 上游：`linuxkid473/gbos-x86`（main 最新 `68f7b82`，2026-12-17）
- fork：`bexino/gbos-x86`；干净 clone：`D:\gbos-pr`
- PR #164：指纹 27c6:6f94 + `--replace-foreign`（分支 `fp-goodix-6f94`）
- PR #165：触控板/键盘文档（分支 `magicbook14-touchpad-keyboard`）
- gh CLI 已登录 `bexino`；`git` 需要 `GIT_SSL_NO_VERIFY=1`。
- 待办：新开英文 PR 修 `install.sh` dualboot 分支的 `gp_rescan` 问题。

---

## 9. 最后提醒

- 所有涉及磁盘/ESP 的操作前，先 `Get-Disk` / `Get-Partition` / `Get-Volume` 复核盘符与卷标；**不要信任本文件里的 E:/F:**。
- 改动前先在 `D:\gbos-x86\fix\` 或 U 盘/ESP 留备份（`grubx64.prev.efi`、`gbos.cfg.before-install`、`grub.cfg.bak-gbos86-*`）。
- 用户偏好：**回复用简体中文，commit message 中文，详细但不啰嗦；不要 `git push` / `reset --hard` / `clean -fd`（除非明确要求）**。
- 如果用户说“Everything works perfectly”，先用上面的第 3 步实测复核一遍，不要仅凭口头结论收工。
