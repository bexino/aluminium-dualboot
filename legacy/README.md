# legacy/ —— 合并前的散装脚本

这些脚本的功能**已全部合并**进根目录的 `gbos86.ps1`，用同义子命令调用：

| 旧脚本 | 现在用 |
|---|---|
| `prep-install.ps1` | `.\gbos86.ps1 prep`（首次安装时自动走这条） |
| `prep-update.ps1` | `.\gbos86.ps1 prep`（已有分区时自动走这条） |
| `post-install.ps1` | `.\gbos86.ps1 finish` |
| `switch-to-grub2win.ps1` | `.\gbos86.ps1 menu` |
| `ensure-grub2win-first.ps1` | `.\gbos86.ps1 menu`（已合并） |
| `write-usb.ps1` | `.\gbos86.ps1 flash` |
| `install-usb-grub.ps1` | `.\gbos86.ps1 flash`（写完自动部署） |

**保留原因**：这些是在真机上跑通过的原始版本，遇到 `gbos86.ps1` 行为异常时可以用来对照、单步复现。
它们把路径写死成 `D:\gbos-x86` 与 `E:`，**换机器不要直接用**。
