# Windows 共享组件

该组件按需运行。请在要共享桌面的 Windows 用户会话中打开，保持共享状态窗口可见或最小化。无需管理员权限、开机任务或新的防火墙规则。

## 首次安装

1. 准备 Windows x64、单屏、支持 NVENC 的 NVIDIA 显卡、.NET Framework 4.8、OpenSSH Server 和 TightVNC 2.x。确认 TightVNC 使用独立密码、仅允许回环连接，RFB 监听 127.0.0.1:5900。确认 5901 未被其他程序占用。
2. 从 [Gyan 的 FFmpeg 7.1 Essentials 构建](https://github.com/GyanD/codexffmpeg/releases/tag/7.1) 下载 `ffmpeg-7.1-essentials_build.zip`。根据 [WinGet 清单](https://github.com/microsoft/winget-pkgs/blob/master/manifests/g/Gyan/FFmpeg/Essentials/7.1/Gyan.FFmpeg.Essentials.installer.yaml) 核对压缩包 SHA-256 为 `FA7D4D7E795DB0E2503F49F105F46ED5852386F0CFDD819899BE3B65EBDE24FC`。将其中的 `bin\ffmpeg.exe` 与本目录里的 .cs、.ps1 放在同一临时目录。仓库和 Mac 应用不包含该程序。
3. 在临时目录执行 `powershell.exe -NoProfile -File .\Install-MyteamVideo.ps1`。脚本再次校验可执行文件，使用系统 C# 编译器构建共享窗口，并复制到当前用户的 MyteamVideo 目录。若该目录已存在，脚本会停止以保护原有文件。
4. 打开 `%USERPROFILE%\MyteamVideo\MyteamVideoHost.exe`。在 PowerShell 执行 `Get-NetTCPConnection -LocalPort 5900,5901 -State Listen` 核对两个监听地址均为 127.0.0.1。不要将这些端口映射到外网。

## 使用限制

- 仅接受一个同时连接。视频走 SSH 的标准输入输出转发，认证后才按需启动 FFmpeg。组件不传输剪贴板、音频和文件。锁屏后请在本机重新打开共享窗口。
- Windows 桌面与 VNC 报告的尺寸必须相同。连接中更改分辨率或显卡切换时请断开重连。编码或解码不可用时改用普通 VNC。
- Mac 与 Windows 均更新到 0.25.2 后，VNC 认证成功才会在同一 SSH 通道发送 128 KiB 测试数据。每次连接根据接收耗时选择 8、14 或 24 Mbps，分别对应 60、90 或 165 FPS 的采集上限。使用本地指针时最高 14 Mbps。旧客户端使用远端指针，旧主机沿用原来的固定参数。
- NVENC 关闭前瞻和 B 帧，按一帧的目标码量设置码率控制缓冲区。静止时不主动重复上一帧。编码延迟、网络抖动和 Mac 显示刷新率都会影响可见帧率。
- 停止 GPU 共享后，可移除安装目录中的 MyteamVideoHost.exe 和 ffmpeg.exe。此操作不影响现有 SSH 和 TightVNC 服务。
