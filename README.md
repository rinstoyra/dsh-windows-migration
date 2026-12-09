# 大肥鱼克隆器

**⭐两步把你的大肥鱼克隆到新设备上⭐**

把旧电脑上的 DSH NEXT 数据和你选中的工作区整理为一个可搬运的备份文件夹。保留会话、附件、配置、插件和文件型 API 凭据，并附带可直接运行的导入脚本。导入优先沿用工程原路径，遇到已有目录时会使用单独的位置，避免覆盖现有数据。

**请务必阅读使用说明后再运行脚本！！**

[使用说明](使用说明.md) · [English README](README_en.md)

## 离线运行与隐私

备份和导入完全在本机离线运行。脚本不发起网络请求、不采集遥测、不自动上传任何数据。备份文件夹可能包含 API 密钥和会话历史，请使用自己控制的加密存储。遇到问题时，可以先检查独立的操作日志，再自行决定是否分享。

## 下载和开始使用

1. 从发布页的附件下载工具 ZIP。 [下载换机工具](https://github.com/1210804389a-dev/dsh-windows-migration/releases/latest)
2. 在旧电脑上解压工具包并阅读使用说明。双击 `Backup-DSH.cmd`，勾选要迁移的整个工作区，然后选择备份位置。
3. 将完整备份文件夹移到新电脑，双击其中的 `Restore-DSH.cmd` 开始导入。

备份和导入都会显示写入百分比、已复制文件数和容量。单个大文件的进度在复制完成后更新。运行结束时，终端会在退出提示上一行显示操作日志的位置。

如需在新电脑上安装 DSH NEXT，请从官方发布页下载 Windows 安装包。建议先使用与旧电脑相同的版本。 [下载 DSH NEXT 2.0.22-next](https://github.com/anywhere-labs/dsh-desktop/releases/tag/v2.0.22-next) · [下载 Windows 便携版 ZIP](https://github.com/anywhere-labs/dsh-desktop/releases/download/v2.0.22-next/DSH-NEXT-2.0.22-next-x64-Portable.zip)

## 测试

从源码目录在 Windows PowerShell 中运行以下命令。测试使用模拟数据。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Test-Synthetic.ps1
```
**MacOS版本锐意开发中**
