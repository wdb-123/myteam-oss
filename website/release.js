// 由 scripts/publish-site.sh 在每次 release 后自动生成，请勿手改。
window.MYTEAM_RELEASE = {
  "version": "0.26.39",
  "build": "170",
  "date": "2026-12-22",
  "minimumSystem": "14.0",
  "chip": "Apple 芯片",
  "file": "downloads/Myteam-0.26.39-170.zip",
  "size": 20644359,
  "sha256": "ca931b93d62888f822938039bb030c243efb71c70e9b00bde0882beb7cac8eb5",
  "title": "员工本机配音",
  "notes": [
    "在员工卡片中绑定项目并授权「工作区读写」，可以直接要求员工生成本机旁白并混音。只读任务、秘书和日报无此能力。已有脚本可用环境变量 `MYTEAM_SAY` 指向的本轮工具，按 `\"$MYTEAM_SAY\" -v Reed -r 215 -o 旁白.wav '解说内容'` 调用。它只生成新文件，支持 Reed、Tingting、Eddy 和英文 Samantha，输出为 22050 Hz 单声道 WAV。工具需要本机 Python 3。每段 1–400 字，语速 90–360，每次任务最多 80 段。",
    "由 Myteam 使用系统语音生成并校验声音，员工继续在原有项目权限内完成剪辑。Cage 仅在已授权读写的共享副本中使用本轮文本请求，无权调用主机脚本。无需麦克风、云端语音账号或全盘访问。运行 `.build/debug/MyteamSmokeTests --check-member-speech` 可在安装了 Codex CLI 的 Mac 上，用临时目录验证本机语音和真实沙箱的协作，不调用模型。"
  ],
  "github": "https://github.com/wdb-123/myteam-oss/releases/download/v0.26.39/Myteam-0.26.39-170.zip",
  "releasePage": "https://github.com/wdb-123/myteam-oss/releases/tag/v0.26.39"
};
