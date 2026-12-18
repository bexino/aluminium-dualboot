# handoff-2.md — gbOS86（Aluminium OS）双系统项目交接

> 写于 2026-12-18 21:40（GMT+8），给**完全没有上下文**的新会话。
> 更细的逐条工作记录在 `C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\.workbuddy\memory\2026-12-18.md`（UTF-8，用 Python/Read 读，bash 直接 cat 可能乱码）。

---

## 1. 我们在做什么

- **目标**：在 HONOR MagicBook 14 2026（BCC-N / DMI M1070，Intel Core Ultra X7 358H **Panther Lake**，Arc B390 Xe3 核显，BIOS 1.04，1 TB YMTC NVMe，Windows 11 中文版）上安装 Android 桌面系统 **gbOS86**（GitHub: `linuxkid473/gbos-x86`），与 Windows 双启动；启动菜单最终用 **Grub2Win** 提供。
- **重要概念纠正**：用户原始文档（`report.md`）里的 "Aluminium OS"（泄露 GSI、XDA 上 QEMU WIP）和实际能装的社区 x86 移植 **gbOS86** 不是一回事。gbOS86 没有预编译镜像，是我们从 Google recovery 镜像自己构建的。这台 Panther Lake 是社区几乎无实测的机型，触控板、键盘、指纹三项都是我们逐项修通的。
- **用户偏好**：给结果、给能照做的步骤；**给上游的 PR 必须全英文**（title/body/commit message/新增文档/注释——曾因中文被要求 1 分钟内改回）；本地 commit message 按用户规则用简体中文；尽量不要拿问题反问他，能自己查证就查证。
- **GitHub**：`gh` CLI 已登录账号 **bexino**（`magicbook14_fixed` 的作者，也是本机用户）；fork `bexino/gbos-x86`；上游 `linuxkid473/gbos-x86`。
- **当前阶段**：已从 U 盘 live 推进到**安装进内置 NVMe**（Windows 未受损），正在收尾 **Grub2Win 启动菜单切换**。

---

## 2. 关键路径与环境（先看这一节，路径很容易搞错）

### 2.1 磁盘现状（2026-12-18 21:30 实际查询）

**只有内部 Disk 0 在线；U 盘当前未插入。** 内置安装后 **E: 盘符现在属于内置 GBOSSYS，不再是 U 盘**！

| 分区 | 盘符/卷标 | 格式 | 大小 | 说明 |
|---|---|---|---|---|
| p1 | （无盘符，ESP） | FAT | 300 MB | Windows ESP + `\EFI\gbos86\`（GBOS 启动文件） |
| p2 | MSR | — | 16 MB | Windows 保留 |
| p3 | C: 「系统」 | NTFS | 150 GB | Windows（剩约 48 GB） |
| p4 | D: 「软件」 | NTFS | 653.6 GB | 数据盘（剩约 478 GB） |
| p5 | **E: `GBOSSYS`** | FAT32 | 12 GB | 内置 gbOS86 系统盘（剩约 7.55 GB）；日志在 `E:\gbos\logs\` |
| p6 | （无盘符）`GBOS_DATA` | ext4 | 138 GB | gbOS86 的 `/data`；Windows 下不可见（GUID `0fc63daf-…`） |

- U 盘（SanDisk 57.3 GB）里还躺着当年写的 6.3 GB live 镜像（p1 EFI 256 MB label `GBOS_EFI` + p2 6 GB `GBOS`），里面的旧 live 系统**不是**当前主系统；插上后盘符会重新分配。
- **内置 ESP（p1）里**（需管理员 `mountvol X: /s` 或 `\\?\Volume{GUID}\` 访问，`diskpart assign letter` 对 ESP 无效）：
  - `\EFI\gbos86\BOOTX64.EFI` —— gbOS86 原内核（**33,551,360 字节**；`prep-install.ps1`/`prep-update.ps1` 用它做大小校验）
  - `\EFI\gbos86\grubx64.efi` —— 我们的 GRUB 菜单（默认带修复：`i8042.dumbkbd=1` + initrd；另有 verbose、Windows 项）；可能已被 `switch-to-grub2win.ps1` 换成 0 秒直进版并留有 `grubx64.prev.efi`
  - `\EFI\gbos86\acpi_override.cpio` —— 含 `kernel/firmware/acpi/SSDT29.aml`（触控板 ACPI 覆盖）
  - `\EFI\Microsoft\...` —— Windows 引导文件，**别碰**
- **Grub2Win**：装在 `C:\grub2`（3.0.5.6）。它把 `{bootmgr}` 的 path 改成了 `\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`（即 固件第一项 `{bootmgr}` = Grub2Win 菜单）。
  - 自定义菜单项：`C:\grub2\windata\customconfigs\GoogleBookOS.cfg` → `search --no-floppy --file --set=root /EFI/gbos86/grubx64.efi` + `chainloader /EFI/gbos86/grubx64.efi`（Hotkey=g）
  - `C:\grub2\grub.cfg` 是**自动生成**的（21:17 版本：Windows 11、GoogleBook OS、Boot Info、Shutdown、Reboot、Firmware 六项，timeout 9，default=Last Booted OS）；备份 `grub.cfg.bak-gbos86-*`
  - `C:\grub2\userfiles\usersection.cfg` 当前 0 字节（之前想用 user-section 方式，后来改成了 customconfigs 方式）
- **内置 GBOSSYS 的 `gbos.cfg`（`E:\gbos\gbos.cfg`）当前关键值**：
  - `KSU_MANAGER=0`（KernelSU 用户态关闭）
  - `FINGERPRINT=1`、`FINGERPRINT_REPLACE_FOREIGN=1`
  - `GBOS_INSTALL_MODE=dualboot`、`INSTALL_DISK=nvme0n1`（安装器遗留）、`MODE=boot`
- **内置 `E:\gbos\gbos_fp` = 53,632 字节**（含 6f94 + `--replace-foreign` 版本，我们部署的）；`E:\gbos\hook.sh` 也是我们改过的（`6384|6f94` + `FINGERPRINT_REPLACE_FOREIGN` 传参）。

### 2.2 工作目录与仓库

- **`C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05`**（工作区）：
  - `write-usb.ps1`（历史：整盘写 U 盘脚本）
  - `install-usb-grub.ps1`（历史：给 U 盘 p1 装 GRUB，用 `\\?\Volume{GUID}\` 路径绕过 ESP 盘符问题）
  - `prep-install.ps1`（U 盘 p1 放原内核 `EFI\gbos86\BOOTX64.EFI` + 安装版 GRUB `EFI\BOOT\BOOTX64.EFI`，改 `E:\gbos\gbos.cfg` 为安装模式）
  - `prep-update.ps1`（内置 ESP 放内核；GBOSSYS 放 `gbos\metadata.img` 与 `gbos\logs`，供安装器 Update 分支续装）
  - `post-install.ps1`（内置 ESP 放 `grubx64.efi` + `acpi_override.cpio`；`bcdedit /copy {bootmgr}` 建 "gbOS86 GRUB" 启动项并置顶；恢复 U 盘 cfg）
  - **`switch-to-grub2win.ps1`（20:54）**：把 ESP `\EFI\gbos86\grubx64.efi` 换成 0 秒直进版（备份 `grubx64.prev.efi`），并把 `{fwbootmgr} displayorder` 的第一位改回 `{bootmgr}`（= Grub2Win）
  - **`ensure-grub2win-first.ps1`（21:09）**：核对/设置固件第一启动项为 Grub2Win（`{bootmgr}`）
  - 以上 4 个新脚本（除最后两个外）是 12-18 05:xx 另一段会话写的；**`switch-to-grub2win.ps1` / `ensure-grub2win-first.ps1` 是否已在管理员终端运行、是否重启验证过：交接时未知，先看它们内容并核对实际状态**。
  - `magicbook14_fixed/` —— `bexino/magicbook14_fixed` 的 clone（Apache-2.0）：触控板 SSDT29、键盘 `i8042.dumbkbd=1`、指纹 libfprint 参考
  - `gbos-x86/` —— 早期研究 clone（CRLF、未同步后续改动），**不是**主要构建树
- **`D:\gbos-x86`**：主构建/实验树（git，分支 `main`，提交 `c1026f1` → `231224d` → `3dd3d2f`）。含：
  - `dist/gbOS86-20261217.img`（6.3 GB，p1 已含 GRUB 更新；**不要拿它重刷/覆盖现在的内置安装**）
  - `lapis/parts/`（Google 分区提取物，`system_a.img` 等）
  - `usb/`（源码）、`build.sh` 等
  - **`fix/`**：`GBOSKRN.EFI`（原内核）、`SSDT29.aml`、`acpi_override.cpio`、`grub-usb-install.cfg` / `grub-installed.cfg` / `grub-installed-0s.cfg`、`esp/grubx64.efi` / `esp/grubx64-0s.efi` / `esp/usb-bootx64-install.efi`、`metadata.img`（64 MB ext4 label `GBOS_META`）、`gbos_fp.6f94` / `gbos_fp.replace`（当前二进制）、`patch_*.py`、`build_*.sh`、`qemu-*.png`（QEMU+OVMF 验证截屏）、`backup-fp-orig/`（原始 6384 版 gbos_fp/hook.sh）、`backup-install/gbos.cfg.before-install`
- **`D:\gbos-pr`**：fork 的干净 clone（基于 upstream `main` 68f7b82）：
  - 分支 `fp-goodix-6f94` → PR #164（英文 commit `80a2f9f` + `b50ae5a`）
  - 分支 `magicbook14-touchpad-keyboard` → PR #165（英文 commit `37a023d`）
  - 分支 `main` = upstream 68f7b82
- **`D:\WSL\Debian`**：WSL2 Debian（root 用户；`wsl.exe -d Debian -u root -- bash ...`）。已装：podman、clang、lld、erofs-utils、gcc、grub-efi-amd64-bin、mtools、cpio、binutils、file、lz4、zstd 等。`/root/fpwork/libs` 是从 `system_a.img` 抽出的 Android 库（编 `gbos_fp` 用）。
- **`D:\usb-backup`**：原 `E:\image` 三个 ISO 备份（FirPE / Win11 / Fedora）。
- **`D:\Personal\Documents\antigravity\Aluminium\`**：`report.md`（最初需求）、`INSTALLATION-GUIDE.md`（旧教程，Step 4 的 Ventoy 路线已被实测否定，且是 U 盘 live 流程，**不是**现在内置安装流程，只可参考历史）、本文件。

---

## 3. 已经完成了什么

### 3.1 构建环境与镜像（历史）

- WSL 起初未安装→用户管理员装好 Debian→我们把 Debian 迁到 `D:\WSL\Debian`；仓库复制到 D 盘（C 盘空间不够）。
- Google 7.3 GB `recovery.zip` 与 modules/firmware(v35，含 Panther Lake xe GuC)/KernelSU/updater 等全部预下载校验；`build.sh --standard` 走通。
- 踩过并解决：Docker Hub 被墙（busybox 改从清华源 deb 解包绕过 podman；镜像组装改用本地工具 `assemble-local.sh`）；**GitHub/Windows git autocrlf 引起的 CRLF** 让 `patched/MANIFEST` 等带 `\r` → hook 读文件名失败 → 5 个补丁全未打 → keystore2 崩溃重启（在 `E:\gbos` 把 995 个文本转 LF 后进桌面）。
- 产物 `gbOS86-20261217.img`（6.3 GB）整盘写入 SanDisk U 盘（Ventoy 文件引导 raw GPT img 走不通：stage0 找不到 `LABEL=GBOS`；Memdisk/vDisk 也不行）。

### 3.2 触控板 + 键盘（已在真机 boot-2/boot-3 验证）

- 现象：触控板不枚举；stage0 日志 `AE_AML_INTERNAL ... Aborting method \_SB.GINF ... (SSDT:I2C_DEVT) while loading table`；键盘需要 `i8042.dumbkbd=1`。
- 根因：OEM SSDT29（`HONOR`/`I2C_DEVT`，rev 0x1000）在表加载期执行 module-level `GNUM()`；键盘是 i8042。
- 修复：用 `magicbook14_fixed` 的 `SSDT29.aml`（`GNUM()` 移入 `_INI`、`TPTD[0]=0x03`）做 `acpi_override.cpio`（initrd 内 `kernel/firmware/acpi/SSDT29.aml`）。内核配置：`CONFIG_ACPI_TABLE_UPGRADE=y`、`CONFIG_CMDLINE_BOOL=y`（`CMDLINE_OVERRIDE` 未设，引导器参数追加）、**未开** `ACPI_TABLE_OVERRIDE_VIA_BUILTIN_INITRD` → 必须外部 initrd → 用 GRUB standalone 做引导器传 `i8042.dumbkbd=1` + initrd。
- 验证证据：`hw.txt` cmdline 含 `i8042.dumbkbd=1`；`stage0-dmesg.txt` 有 `ACPI: Table Upgrade: override [SSDT- HONOR-I2C_DEVT]`；`hwdetect.txt`/`kmsg.log` 出现 `CST3340:00 36B6:C001 Touchpad`（`i2c_hid_acpi`）。
- U 盘阶段写法（历史）：p1 `EFI/BOOT/BOOTX64.EFI`=GRUB、`EFI/BOOT/GBOSKRN.EFI`=原内核、`EFI/BOOT/acpi_override.cpio`。
- 内置阶段写法：ESP `\EFI\gbos86\`: `BOOTX64.EFI`=原内核、`grubx64.efi`=GRUB、`acpi_override.cpio`；`grub-installed.cfg` 里默认 `linux /EFI/gbos86/BOOTX64.EFI i8042.dumbkbd=1` + `initrd /EFI/gbos86/acpi_override.cpio`，另有 verbose 与 Windows（chainloader `/EFI/Microsoft/Boot/bootmgfw.efi`）项；Grub2Win 的 `GoogleBookOS.cfg` 再 chainload `/EFI/gbos86/grubx64.efi`。

### 3.3 指纹（Goodix 27c6:6f94）

- 硬件是 **27c6:6f94**（`Goodix USB2.0 MISC`），与 Latitude 7320 的 6384 同属 Goodix MOC（libfprint `goodixmoc` 同一张设备表）。
- 已做（源码在 `D:\gbos-x86` 提交 `231224d`、`3dd3d2f`；部署到内置 `E:\gbos\gbos_fp`、`E:\gbos\hook.sh`；PR #164）：
  - `usb/hook.sh`：`gbos_goodix_fp()` 接受 `6384|6f94`；日志改 `6384/6f94`
  - `fingerprint/goodix.h`：`GOODIX_PID_MAJESTIC 0x6f94`；`goodix_probe_node()` 接受两 PID
  - `fingerprint/gbos_fp.c`：传感器描述用动态 `Goodix fingerprint sensor (27c6:%04x)`
  - `--replace-foreign` opt-in：`struct fp_policy.delete_foreign`；`fp_on_duplicate()` 遇到 `FP_KEEP_NOT_GBOS`（他系统模板）且开关为真时删除该模板并让 `fp_enroll()` 重启录入
  - `usb/hook.sh`：`gbos.cfg` 的 `FINGERPRINT_REPLACE_FOREIGN=1` → 给 gbos_fp 传 `--replace-foreign`
  - `usb/gbos.cfg` 文档注释；`fingerprint/goodix_sim_test.c` 新用例；`tools/test_gbos_fp.sh` 新检查
  - `usb/gbos_fp` 重编（53,632 字节）
- 测试全过：`tools/test_gbos_fp.sh` → `GBOS_FP_TEST_PASS`；`fingerprint/build.sh` 自测 → `GOODIX_PROTOCOL_TEST_PASS`、`GOODIX_SIM_TEST_PASS`、`FP_LOG_TEST_PASS`。
- 真机日志（**boot-4**，注意 E: 是内置 GBOSSYS）：`sensor 27c6:6f94 firmware 01010106`、`registered ...IFingerprint/default`、`data persistent ... this is the install's /data`。传感器里原有外来模板：`FP1-20261128-7-940D9D01-fedora` 与 `FP1-20260905-2-0624F66E-honor`；12:48 的日志只剩 `-honor` 一个被 keep（fedora 可能已被 `--replace-foreign` 删掉）；**13:02 出现 `command d0:00 acknowledgement receive failed: -110` 与 `user 10: sensor unavailable for template cleanup: -110; retried at the next enroll`**。之后是否录入成功/锁屏解锁可用：**交接时未知**，需查 `E:\gbos\logs\boot-5+` 和实机。
- KernelSU：`KSU_MANAGER=0` 让 `ksu/install.sh` 直接 exit（不装 manager/ksud）；内核 `CONFIG_KSU=y` 编译在内核里，彻底移除要重编内核——**没有做，也不值得**。

### 3.4 安装到内置硬盘（已完成，Windows 未受损）

- 布局：p5 `GBOSSYS` 12 GiB FAT32 + p6 `GBOS_DATA` 138 GiB ext4；Windows p3/p4 未动。
- 用 gbOS86 自带安装器 `usb/install.sh` 的 dualboot 模式；第一次（boot-6）在热改分区表后 `mount EFI failed: No such device or address`（mdev 节点瞬态）→ 重启（boot-7）进 "Found existing install" → **Update 分支**续装：
  - 前提：ESP 需先有 `\EFI\gbos86\BOOTX64.EFI`（`prep-update.ps1`）；Update 分支**不会**自动建 `gbos/metadata.img`（我们预备了 `fix/metadata.img` 并放进 `E:\gbos\`）
  - `Verifying ...` 屏幕不输出进度、只写 install.log（`ok ...`），实际 15+ 分钟完成；用户曾以为卡死强制重启，但 Windows 侧对 `F:\gbos` 与 `E:\gbos` 全量 SHA256 对比：5357 文件 4.65 GB，0 missing 0 bad；installed `gbos.cfg` = `MODE=boot`；安装实际完成。
- `post-install.ps1` 曾让 GRUB 菜单工作（内置 ESP 的 grubx64.efi + acpi cpio + bcdedit 启动项）。
- 内核**没有启用 `CONFIG_EFIVAR_FS`** → 安装器不会注册 UEFI NVRAM 启动项；所有启动项都得在 Windows 用 `bcdedit`/Grub2Win 配。

### 3.5 向上游提交的 PR（都 OPEN / MERGEABLE，英文）

- **PR #164** https://github.com/linuxkid473/gbos-x86/pull/164
  - 分支 `bexino:fp-goodix-6f94`（`80a2f9f` 6f94 支持 + `b50ae5a` replace-foreign）
  - 正文英文：Summary（两部分）、Changes（两 commit）、How to use、Tests、Hardware status（27c6:6f94 部分已硬件验证；`--replace-foreign` 结果“待补”）
- **PR #165** https://github.com/linuxkid473/gbos-x86/pull/165
  - 分支 `bexino:magicbook14-touchpad-keyboard`（`37a023d`）
  - 新增 `docs/honor-magicbook14-2026.md`（英文）+ `docs/honor-magicbook14-2026/{SSDT29.aml,grub.cfg,build-bootfix.sh}` + `HANDOFF.md`
  - 注：PR 是给 U 盘阶段写的（`EFI/BOOT/BOOTX64.EFI` 换 GRUB）；内置安装的布局（`EFI/gbos86/`）在文档里没写，后续可在 PR 或新 PR 里补
- 两个 PR 的 `HANDOFF.md` 记录已按仓库 `AGENTS.md` 要求加 `Co-Authored-By: DeepSeek-V4.1-Flash <noreply@deepseek.com>`。

---

## 4. 当前卡在哪（交接时未知 / 待确认的事）

1. **Grub2Win 切换的最终状态未知**。最后动作是写了 `switch-to-grub2win.ps1`（20:54）和 `ensure-grub2win-first.ps1`（21:09）；是否已在管理员 PowerShell 跑过、是否重启测过，从文件时间看不出来。需要核对：
   - 管理员 `bcdedit /enum firmware`：`{fwbootmgr}` 的 displayorder 第一位是不是 `{bootmgr}`（Grub2Win 的 `{bootmgr}` path 已是 `\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`）；`post-install.ps1` 建的 "gbOS86 GRUB" 条目是否还在它前面。
   - ESP `\EFI\gbos86\grubx64.efi` 是否已是 0 秒版（3,600,384 字节，应有 `grubx64.prev.efi` 备份）。
   - 重启后是否出现 Grub2Win 菜单（Windows 11 / GoogleBook OS 两项），两项是否都能启动。
2. **指纹录入/解锁的最终结果未知**（见 3.3 末尾，13:02 的 `-110` 超时；`E:\gbos\logs` 最新还是 boot-4）。需要看新 boot 日志与实机。
3. **系统更新（Modified）**：内置 `E:\gbos` 没有 `system.manifest`（非官方发布 set + 被我们改过文件），Updater 会显示 Modified 警告。PR 未处理这个；12 GB GBOSSYS 剩 7.55 GB，带新 `super.img` 的大更新有空间风险；而且我们改的 `hook.sh`/`gbos_fp`、`gbos.cfg` 与 EFI 文件在更新时的保留/覆盖关系要看 `docs/system-update.md`（内置布局下内核在 `EFI/gbos86/BOOTX64.EFI`，`KREL` 会优先它；GRUB 是 `EFI/gbos86/grubx64.efi` 不被 `su_kernel_put` 覆盖，但**内核更新后 GRUB 菜单仍指向 `EFI/gbos86/BOOTX64.EFI`，可正常工作**；`acpi_override.cpio` 不在更新清单里）。
4. PR 等待维护者反馈；用户可能会继续要求改 PR（**必须英文**）。

---

## 5. 下一步计划

1. **完成/验证 Grub2Win 启动链**
   - 读 `switch-to-grub2win.ps1`、`ensure-grub2win-first.ps1` 确认行为；管理员 PowerShell 运行（需 UAC）；重启验证 Grub2Win 菜单 → Windows 11、GoogleBook OS 都能进；gbOS86 默认 0 秒进（带触控板键盘修复）。
   - 回退路径：开机 F12 → Windows Boot Manager；或管理员 `bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst` / 用 Grub2Win 的 Manage EFI Boot Order。
2. **验证指纹**：进内置 gbOS86 录入指纹→锁屏解锁；失败看 `E:\gbos\logs\boot-N\fingerprint.txt` 与 `kmsg.log` 中 `gbos_fp` / `fingerprint` 行。若 `-110` 持续，检查 gbos_fp 的 sensor 超时重开逻辑（`Goodix sensor did not answer ... reopening it in 600 ms`）与 USB 电源管理，必要时再发一个英文 commit 到 PR #164。
3. 把最终硬件结论补进 **PR #164** 的 Hardware status（英文）；若用户要求，PR #165 补内置安装（`EFI/gbos86/` 布局）的说明。
4. 可选的收尾：`C:\grub2\grub.cfg` 的备份/固化，避免 Grub2Win Apply 后自定义项丢失（当前 `windata\customconfigs\GoogleBookOS.cfg` + 自动生成的 grub.cfg 在 21:17 是有的）；检查 U 盘 p1 是否还留着旧 OS 的 `gbos86 GRUB` NVRAM 项。
5. 不要重启/改写没有把握的东西：用户对“反复重启/装坏”很敏感，**每步先想好回退**。

---

## 6. 踩过的坑（绝对不要再踩）

1. **不要在 Windows 里用 E: 判断 U 盘**：内置安装后 **E: 是内置 GBOSSYS**；U 盘插上会抢别的盘符（或 U 盘根本不在）。所有脚本里的 `E:\gbos` 现在指的是内置盘。
2. **不要重刷 D 盘那份 6.3 GB to U 盘镜像**：U 盘 live 是历史；重刷会覆盖 U 盘上已修的 LF/hook/gbos_fp（镜像 p2 是旧 CRLF 版）。内置系统已是独立安装，别动它。
3. **Ventoy 引导 raw GPT img 不可行**：stage0 找不到 `LABEL=GBOS` → BusyBox shell。Ventoy Memdisk 仅适合“启动后不挂镜像”；vDisk 要 guest 内 `vtoyboot`。只能用整盘 dd。
4. **CRLF 是大坑**：Windows git autocrlf 把仓库文件转 CRLF；`usb/patched/MANIFEST` 带 `\r` 会让 `hook.sh` 读取的补丁文件名带 `\r` → `PATCH-STATUS 0 applied` → `libkm_compat` 没绑定 → keystore2 4 次崩溃 → init 自动重启。改任何源码/文本给 Linux 用前先确认 LF；D 盘仓库已统一转 LF，`D:\gbos-pr` 只在必要文件上保持 LF。
5. **PowerShell 5.1 脚本要有 UTF-8 BOM**，否则中文注释把语法搞崩；用 `powershell -NoProfile -ExecutionPolicy Bypass -File ...`，脚本放 `C:\...` 或 `D:\` 不要带奇怪字符。
6. **ESP 分区没有盘符时，`diskpart assign letter` 给 removable U 盘的 ESP 不生效**；访问 ESP 用 `\\?\Volume{GUID}\`（.NET File/Directory API 可用）或管理员 `mountvol X: /s`。没有管理员权限时 `Directory.Exists` 能看见、列目录被拒。
7. **`wsl.exe -d Debian -u root -- bash -lc "含 $变量的命令"` 会吞 `$var`** → 把命令写成脚本文件（`/mnt/d/...`）再跑，或用字面路径。`dd bs=1` 在 9p 文件系统极慢（用 Python 切片/大 bs）。**Debian 的 `readelf` 是本地化输出**（"类型: DYN"），跑 `fingerprint/build.sh` 等要 `LC_ALL=C`。
8. **Docker Hub 不可用**（busybox/alpine 拉不下来）：gbos_fp 用 Debian 自带 `clang`+`ld.lld`+`gcc` 编（`CC=clang LD=ld.lld READELF=readelf HOSTCC=gcc LIB_DIR=/root/fpwork/libs OUTPUT=... sh build.sh`，`/root/fpwork/libs` 来自 `fsck.erofs --extract` `lapis/parts/system_a.img` 与 runtime apex）；改 `fp_policy` 结构体后**所有位置初始化（含 `goodix_sim_test.c`）都必须补新字段**否则 `-Werror=missing-field-initializers`。
9. **内核限制**：内置 cmdline 固定；`i8042.dumbkbd=1` 只能靠引导器追加；ACPI 覆盖必须外部 initrd；内核**没有 EFIVAR_FS**，安装器不会建 NVRAM 启动项。
10. **安装器陷阱**：dualboot 热改分区表后当次 `mount EFI failed`（mdev 节点错）是瞬态，**重启后走 Update 分支**；Update 分支要求 ESP 已有 `EFI\gbos86\BOOTX64.EFI`，且不会自动建 `metadata.img`；其 **Verifying 屏幕不输出进度**（写 install.log），可能 15+ 分钟，**别以为卡死而强制关机**。
11. **Grub2Win**：`C:\grub2\grub.cfg` 是自动生成的，别长期手改；自定义菜单项通过 `windata\customconfigs\*.cfg`（目前 `GoogleBookOS.cfg`）；Apply 会重写 grub.cfg；`{bootmgr}` 被 Grub2Win 接管（`\efi\grub2win\g2bootmgr\gnugrub.kernel64.efi`），"第一项 = Grub2Win 菜单"；固件顺序用 `bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst` 或 Grub2Win 的 Manage EFI Boot Order。
12. **给上游的 PR 必须全英文**（title/body/commit/文档/注释）；`gh pr edit`、`gh pr create` 用英文 body 文件；本地 commit 按用户规则中文。`git push` 需 `GIT_SSL_NO_VERIFY=1`（schannel 吊销检查/openssl CA 坑）；`git fetch origin <branch>` 不更新 remote-tracking ref，`--force-with-lease` 要带显式 `分支:旧sha`。
13. **在这个 bash 工具里，heredoc 含反引号/引号/中文容易解析失败** → 用 Write 工具写 `.py`/`.md` 再执行；`git add -A` 前别把临时消息文件放仓库里（曾误提交 `_msg.txt` 又 soft reset）。
14. **Git Bash 命令行参数过长会 `WinError 206`**（批量 `git checkout` 上千文件）→ 用 `git checkout --pathspec-from-file=...`；`git add -A` 后大量 LF 转换会污染 diff（用 allowlist 还原无关文件）。
15. **KernelSU 内核态移除要重编内核**（docker `gbos-kbuild` + 内核源码 volume + clang 工具链），不要为了洁癖去搞；用户态 `KSU_MANAGER=0` 已让它不装 manager/ksud。
16. **live U 盘 `/data` 是 tmpfs**（每次启动重置，指纹需重录）；内置安装后 `/data`（`GBOS_DATA`）才是持久的。不要把 U 盘时代的“每次要重录指纹”结论带到内置系统。
17. **`--replace-foreign` 会删传感器里他系统（Windows Hello / fprintd）的同一指纹模板**；只在用户明确接受时用；gbos_fp 默认 `FP_KEEP_NOT_GBOS` 不删。
18. **事实必须诚实**：PR 状态里没验证的就写"pending"；`boot-4` 的 `-110` 未查清前不要宣称指纹解锁成功。
