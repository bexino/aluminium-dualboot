# Aluminium OS / gbOS86 双系统安装教程（HONOR BCC-N 专用）

> 生成日期：2026-12-16　｜　适用机型：HONOR BCC-N（Core Ultra X7 358H / Arc B390 / 1TB NVMe / 32GB）
> 引导方案：Grub2Win（备选 rEFInd）　｜　镜像载体：Ventoy U 盘（E:，MBR 分区表，免清除）

---

## 0. 先读这一节：三个必须知道的事实

这份教程能让你"照着做"，但有三个现实必须先摆到台面上，免得你白干一整晚：

1. **`E:\image` 里没有 Aluminium OS 镜像。** 你要装的东西，社区里真正能移植到 x86 的叫 **gbOS86**（Googlebook OS 的社区 x86 移植版），它**不提供成品 ISO**，只能自己构建。`Aluminium OS` 是另一个泄露 GSI 项目，XDA 上仍是 WIP（音画都没修好、无裸机镜像），本教程不走那条路。

2. **你这颗 CPU 踩在社区支持的刀尖上。** Core Ultra X7 358H 是 Panther Lake。gbOS86 官方硬件表里唯一的 Panther Lake 测试机（Framework 13 Pro / Core Ultra 5 325）状态是 **"Fix pending / 曾黑屏"**，原因是 xe 显卡驱动缺 GuC 固件——**好消息**是固件修复版 v35 已被当前构建脚本内置拉取（见 `build.sh` 第 197-198 行 `REL_FW=.../v35`）；**坏消息**是 Arc B390（Xe3 架构，比测试机的核显更新）**社区零实测**。所以第 4 步的验证绝不能跳过。

3. **gbOS86 的 "Install" 菜单会擦掉整块盘**，绝不能选它。本教程改用项目自带的**官方非破坏性双启动脚本** `tools/install_dualboot.sh`：它只在未分配空间里新建分区，不碰 Windows 的 C:/D: 和 BCD，并在第 1 步做了双重备份。

> 全程目标：**Windows 100% 安全**。任何让你"格式化 C 盘 / 清空整盘 / 关闭 BitLocker 且没备份"的操作，本教程都不会出现。

---

## 1. 开工前的 Windows 侧准备（必做，约 10 分钟）

### 1.1 权限与备份

- 所有命令行操作都用**管理员权限**（Win+X → 终端管理员）。
- 备份 EFI 分区（系统性保险，出问题靠它回滚）：

以管理员打开 CMD，先给 EFI 分区临时分配盘符 S:（下面 diskpart 里 `select partition 1` 对应那个 300MB 的 System 分区——先用 `list partition` 核对 Type 为"系统"的那一项，编号不一定是 1）：

```cmd
diskpart
list disk
select disk 0
list partition
select partition 1
assign letter=S
exit
```

然后备份整个 EFI 分区和 BCD 到 D 盘：

```cmd
mkdir D:\EFI-BACKUP
xcopy S:\* D:\EFI-BACKUP\ /E /H /K /Y
bcdedit /export D:\EFI-BACKUP\BCD-backup
```

- 备份好后，把 S 盘符卸掉，避免干扰：`diskpart → select volume S → remove letter=S → exit`

### 1.2 关闭快速启动 + 修正双系统时间

```cmd
:: 关闭 Windows 快速启动（防止 NTFS 挂载损坏 / AX211 网卡固件锁死）
reg add "HKLM\SYSTEM\CurrentControlSet\Control\Power" /v HiberbootEnabled /t REG_DWORD /d 0 /f

:: 让 Windows 按 UTC 处理硬件时钟，避免双系统切换差 8 小时
reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f
```

> 注意：改 `RealTimeIsUniversal=1` 后，Windows 里的时间可能会**一次性跳变 8 小时**，属正常现象；若你在域环境/对时间敏感的业务，先斟酌。

### 1.3 关闭 Secure Boot（进 BIOS）

重启按 **F2**（HONOR 一般是 F2，开机瞬间连按）进 BIOS：
- 找到 **Secure Boot** → 设为 **Disabled**。
- 顺手确认 **Boot Mode = UEFI**（不要 CSM/Legacy）。
- 保存退出。

> HONOR 消费本 BIOS 选项可能隐藏。若找不到 Secure Boot 开关，先在 Windows 设置 → 恢复 → 高级启动 → UEFI 固件设置 里进；仍找不到就跳过，但后续 Grub2Win/gbOS86 可能因签名被拦，到时再回来处理。

### 1.4 检查 BitLocker

```cmd
manage-bde -status
```
如果 C 盘或 D 盘显示"保护状态：已启用"，**先暂停**：
```cmd
manage-bde -protectors -disable C:
manage-bde -protectors -disable D:
```
> 构建和分区期间保持暂停，全部完成后再 `-protectors -enable` 恢复。不暂停会导致重启后要求恢复密钥。

---

## 2. 搭建构建环境（WSL2 + podman，约 30-60 分钟，一次性）

构建必须在一个 Linux 环境里跑。你机器上 WSL 已启用但**没装任何发行版**，podman 也没装。按下面装：

### 2.1 安装 Ubuntu 到 D 盘（避免撑爆只剩 35GB 的 C 盘）

```powershell
# 管理员 PowerShell
wsl --install -d Ubuntu-24.04
```
装完会要求设用户名/密码。然后**迁移到 D 盘**：

```powershell
wsl --shutdown
mkdir D:\WSL
wsl --export Ubuntu-24.04 D:\WSL\ubuntu.tar
wsl --unregister Ubuntu-24.04
wsl --import Ubuntu-24.04 D:\WSL\Ubuntu D:\WSL\ubuntu.tar --version 2
```
> 迁移后默认用户可能变 root。若要恢复普通用户：`Ubuntu-24.04 config --default-user <你的用户名>`（若无此命令可忽略，root 也能构建，只是不推荐长期用）。

### 2.2 在 Ubuntu 里装构建依赖（含 podman）

进 WSL：`wsl -d Ubuntu-24.04`，然后：

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y podman git curl python3 xz-utils tar ca-certificates
```

> 你要"尽可能用 podman"——已照办。gbOS86 的 `build.sh` 里唯一用到 docker 的地方是拉取 busybox（第 14 行的 `docker run debian:trixie-slim`）。下面用一行 shim 把 docker 命令指向 podman，不改项目源码：

```bash
sudo tee /usr/local/bin/docker >/dev/null <<'EOF'
#!/bin/sh
exec podman "$@"
EOF
sudo chmod +x /usr/local/bin/docker
docker --version    # 应显示 podman version
```

### 2.3 拉取项目源码到 D 盘

WSL 里访问 Windows 的 D 盘在 `/mnt/d`：

```bash
cd /mnt/d
git clone https://github.com/linuxkid473/gbos-x86.git
cd gbos-x86
git log -1 --oneline     # 应能看到 2026-12-13 的提交
```

> 仓库里已经有我克隆好的一份在 `C:\Users\HUAWEI\WorkBuddy\2026-12-16-21-37-05\gbos-x86`，你可以直接用它，省去下载：把它复制到 `D:\gbos-x86` 即可。

---

## 3. 构建 gbOS86 镜像（约 1-2 小时，取决于网速）

### 3.1 先看会下载什么（dry-run，零风险）

```bash
cd /mnt/d/gbos-x86
./build.sh --standard --dry-run
```
它会列出要下载的东西：**Google 恢复镜像 7.7GB**（`dl.google.com`）+ modules 14MB + firmware 70MB 等。确认磁盘够（D 盘剩 697GB，绰绰有余）。

### 3.2 正式构建

```bash
./build.sh --standard -y
```
- `--standard` 生成 **live 安装型 img**（`dist/gbOS86-YYYYMMDD.img`，约 6.7GB），开机有启动菜单（live / install / boot installed），**最适合先验证**。
- 脚本断点续传：中断后重新跑同一条命令即可继续。

构建完成后：
```bash
ls -lh dist/*.img
sha256sum dist/*.img | tee dist/SHA256.txt
```

### 3.3 把镜像放到 Ventoy U 盘

```bash
# E: 在 WSL 里是 /mnt/e
cp dist/gbOS86-*.img "/mnt/e/image/"
sync
```
> `E:\image` 是白名单目录，已有 FirPE / Win11 / Fedora 三个 ISO。拷进去后，Ventoy 菜单会多出 gbOS86 的 `.img` 条目。

---

## 4. 验证能不能跑（关键步骤，绝不能跳过）

> 目的：在**不碰 Windows 分区、不落盘**的前提下，确认 Arc B390 能出画面。

### 4.1 正确路径：整盘写入 U 盘后直接引导（Ventoy 已实测失败，2026-12-18）

> ❌ **Ventoy 文件方式引导 raw GPT img 不通**：实测停在 stage0 的 BusyBox 应急 shell（`~ #`）——Ventoy 用 GRUB loopback 读取 img 里的 BOOTX64.EFI，交给内核后 img 不是块设备，stage0 的 `findfs LABEL=GBOS` 找不到分区。Memdisk 模式明确要求"启动后不再挂载镜像"，Linux vDisk 需要 guest 里跑 vtoyboot——都不适用。**必须把 img 整盘写入 U 盘。**

1. 用 `write-usb.ps1`（管理员 PowerShell）或 Rufus / balenaEtcher 把 `D:\gbos-x86\dist\gbOS86-20261217.img` **整盘写入** U 盘（会清除 U 盘；U 盘内原 ISO 已备份到 `D:\usb-backup`）。
2. 重启，开机按 **F12**（HONOR 启动菜单键；若无效试 F9/Esc）选 U 盘 UEFI 启动。
3. 出现 gbOS86 菜单后选 **"1) Live from USB"**（15 秒无操作也会自动选 1）。

**判断标准：**
- ✅ **成功**：进到 Android 桌面（能看见任务栏/图标）→ 继续第 5 步。
- ❌ **黑屏/重启循环**：先试换一个 USB 口（USB 2.0 更稳）；仍不行转 4.2。

### 4.2 备选：QEMU 验证（不进真机时验证镜像本身）

若 Ventoy 的 IMG 引导不成功，用第 2 步的 Ubuntu 直接跑 QEMU 验证内核与图形栈：

```bash
sudo apt install -y qemu-system-x86 ovmf
# 用 OVMF 固件 UEFI 启动镜像（1024M 内存，4 核）
qemu-system-x86_64 -m 4096 -smp 4 \
  -bios /usr/share/ovmf/OVMF.fd \
  -drive file=/mnt/e/image/gbOS86-*.img,format=raw \
  -net nic -net user
```
> 注意：QEMU 里是软件模拟显卡，**进桌面≠真机 Arc B390 硬件加速可用**。它只能证明"系统能启动到桌面"。真机图形加速最终仍以 4.1 的 Ventoy 实机验证为准。

### 4.3 拿诊断信息（如果失败，发帖求救用）

Live 启动会在 U 盘写日志：`E:\gbos\logs\boot-N\hwdetect.txt`，里面列出识别到的设备、加载的驱动、缺失的固件。把这个文件发到 [gbOS86 论坛](https://gbos86.com/forum/c/support)，尤其是 Panther Lake / Arc B390 的结果，社区很需要。

> **止损红线**：如果 4.1 和 4.2 都进不了桌面，**到此为止，不要做第 5 步**。你的机器不适合跑这套系统，Windows 保持原样即可。

---

## 5.（仅验证成功后）落盘到内置硬盘 + Grub2Win 引导

> ⚠️ 从这里开始会动硬盘分区。**先确认第 1.1 的 EFI 备份、BCD 备份都在 D:\EFI-BACKUP。**
> 好消息：gbOS86 提供了**官方非破坏性双启动脚本** `tools/install_dualboot.sh`，它只在未分配空间里新建分区，**不改任何已有 Windows 分区、不动 Windows 的 BCD**。全程要你手输磁盘序列号二次确认，并有 `--dry-run` 预演。

### 5.1 在 Windows 里压缩出空间（安全，不动现有分区）

在 Windows 磁盘管理（`diskmgmt.msc`）里：
- 右键 **D 盘**（数据盘，剩 697GB）→ **压缩卷** → 输入 `102400`（=100GB）→ 压缩。
- 得到 100GB **未分配空间**。不要格式化、不要建盘符，留着——脚本会自己用这块空间。

> 注意：**不要**把这块空间建成简单卷。必须是"未分配"状态，否则脚本找不到空间。

### 5.2 确认目标磁盘（极其重要，别搞错盘）

在 WSL 的 Ubuntu 里：

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL
```
你要找的是那块 1TB 的 NVMe（一般是 `/dev/nvme0n1`，953.9GB），它有 C:、D: 和 300MB 的 EFI 分区，末尾有 100GB 未分配空间。**反复核对 SIZE 和分区布局，绝不猜。**

### 5.3 用官方脚本预演（dry-run，零风险）

```bash
cd /mnt/d/gbos-x86
sudo ./build.sh --dualboot --target /dev/nvme0n1 --allow-internal --data-size 64 --dry-run -y
```
> `--allow-internal` 是必须的（目标是一块内置 NVMe，脚本默认禁止以防误操作）。
> `--efi-part` 不填则自动识别 EFI 分区（默认就是 C: 旁边那个 System 分区）。
> 输出应显示：将在空闲空间分配 GBOSSYS(12G)、GBOS_META(64M)、GBOS_DATA(64G)，**No existing partition is changed**。核对无误再往下走。

### 5.4 正式落盘

```bash
sudo ./build.sh --dualboot --target /dev/nvme0n1 --allow-internal --data-size 64 -y
```
脚本会：
1. 显示磁盘分区表，让你**手输磁盘序列号**确认（输错即取消，什么都没写）；
2. 用 `sgdisk` 在 100GB 空闲空间新建 3 个分区（GBOSSYS / GBOS_META / GBOS_DATA），**不碰 C:/D:/EFI 里的 Windows 文件**；
3. 数据分区用 `-O verity` 格式化（Play 商店更新必需）；
4. 把内核复制到 EFI 分区的 `EFI/gbos86/BOOTX64.EFI`，并注册一个 UEFI 启动项 "Googlebook OS"（不动 Windows Boot Manager）。

完成后重启，按 **F12** 应该能看到 "Googlebook OS" 启动项——**到这里双启动其实已经可用了，Grub2Win 只是锦上添花**。

### 5.5 安装 Grub2Win 作为统一菜单（你要的方案）

1. 下载 Grub2Win（https://grub2win.com ，免费个人版），右键 `G2WInstall.exe` **以管理员身份运行**。
2. 安装向导：目标选 **C:**，勾上桌面快捷方式。它把 GRUB 模块复制到 EFI 分区，**不覆盖 Windows 的 EFI 文件、不改 BCD**（所以不会触发 0xc000007b）。
3. 装完打开 Grub2Win → `Manage Boot Menu` → 新增自定义条目：

```grub
menuentry "Googlebook OS (gbOS86)" --class android {
    search --no-floppy --file --set=root /EFI/gbos86/BOOTX64.EFI
    chainloader /EFI/gbos86/BOOTX64.EFI
}
```
> 原理：找到内核 EFI 文件就把控制权交给它，全程**不经过 Windows BCD**，因此绕开了那个著名的 0xc000007b 蓝屏坑。

4. 确认 Windows 启动项仍在菜单里（Grub2Win 默认保留），设为默认、超时 10 秒。

> 备选：gbOS86 官方更推荐 **rEFInd**（仓库里自带 `usb/Setup-Boot-Menu.bat` 一键配置）。若 Grub2Win 菜单显示或 chainloader 有问题，可改用 rEFInd——脚本会自动把 Windows 和 gbOS86 都列进菜单，且带一键回滚命令。

### 5.6 双系统时间一致性

进 Windows 后，第 1.2 步已设置 `RealTimeIsUniversal=1`，两边时间应一致；若仍有偏差，在 gbOS86 里把时区设为本地时区即可。

---

## 6. 回滚方案（任何时候想退回纯 Windows）

1. **引导层回滚**（最常用）：管理员 CMD 执行
   ```cmd
   bcdedit /set {fwbootmgr} displayorder {bootmgr} /addfirst
   ```
   让 Windows Boot Manager 回到第一启动项。
2. **彻底还原 EFI**：把 `D:\EFI-BACKUP\*` 用 diskpart 挂回 S: 后原样覆盖回去；BCD 用 `bcdedit /import D:\EFI-BACKUP\BCD-backup` 恢复。
3. **删除 gbOS86 分区**：Windows 磁盘管理里删除那 100GB 分区，合并回 D 盘。
4. **恢复 Secure Boot / 快速启动 / BitLocker**：按第 1 步反向操作。

---

## 7. 发布前确认清单（你照做前，我建议你逐条核对）

- [ ] 理解：没有现成镜像，必须先构建；且 Panther Lake + Arc B390 兼容性未经社区验证
- [ ] 第 1.1 EFI/BCD 备份已完成，文件在 `D:\EFI-BACKUP\`
- [ ] 第 1.2 快速启动已关、UTC 时间已设
- [ ] 第 1.3 Secure Boot 已关
- [ ] 第 1.4 BitLocker 已暂停（若开启）
- [ ] 第 2 步 WSL2 + podman + 源码就绪
- [ ] 第 3 步镜像已构建、已拷入 `E:\image`
- [ ] 第 4 步 **live 验证成功进桌面**（这一步不过，后面全不做）
- [ ] 保留 `hwdetect.txt` 以备求助

---

## 附：关键事实出处

- gbOS86 项目主页与下载/构建说明：https://gbos86.com/download
- 安装与"擦盘"警告：https://gbos86.com/docs/install
- 硬件兼容表（Panther Lake / Framework 13 Pro 状态）：https://gbos86.com/hardware
- 社区双启动 + 0xc000007b 说明：https://gbos86.com/forum/t/19
- **官方非破坏性双启动脚本**：仓库 `tools/install_dualboot.sh`（有安全锁 + 序列号确认 + dry-run）
- Windows 菜单无法引导的内幕 + rEFInd 方案：仓库 `usb/Setup-Boot-Menu.bat`
- 本项目源码：`D:\gbos-x86`（或工作区克隆，commit c1026f1，2026-12-13）
