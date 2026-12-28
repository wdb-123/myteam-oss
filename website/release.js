// 由 scripts/publish-site.sh 在每次 release 后自动生成，请勿手改。
window.MYTEAM_RELEASE = {
  "version": "0.26.52",
  "build": "184",
  "date": "2026-12-24",
  "minimumSystem": "14.0",
  "chip": "Apple 芯片",
  "file": "downloads/Myteam-0.26.52-184.dmg",
  "size": 24650038,
  "sha256": "3911bd3273535883a31ff99806f6dadd1da0be3c073109560f2efcf23c4788e2",
  "title": "电脑配对与实时画面",
  "notes": [
    "- 「电脑」页支持 Windows、macOS、Linux 一次性配对。添加电脑时选择系统，Myteam 生成一条命令，对方在自己电脑上运行一次并告知 12 位配对码即可。全程不输入、不保存对方密码。",
    "- 配对码来自对方 SSH 主机密钥，Myteam 核对一致后才信任该电脑，防止连错主机。",
    "- 配对密钥受限：只能识别系统、获取缩略图、转发对方本机桌面端口和撤销配对，不能打开终端或执行其他命令。卡片菜单可随时撤销，对方删除授权行同样生效。",
    "- 已配对电脑的卡片显示实时缩略图。仅在卡片页可见时约每 6 秒刷新一次，最多同时获取两台，离开页面即停止。画面只保存在内存中。",
    "- macOS 缩略图需对方在「屏幕录制」中允许 sshd-keygen-wrapper；Linux 需已安装高速组件；Windows 通过只在对方登录时运行的「Myteam Thumbnail」任务截图。",
    "- 已安装 Linux 高速组件的电脑需确认更新一次组件，以支持缩略图。"
  ],
  "github": "https://github.com/wdb-123/myteam-oss/releases/download/v0.26.52/Myteam-0.26.52-184.dmg",
  "releasePage": "https://github.com/wdb-123/myteam-oss/releases/tag/v0.26.52"
};
