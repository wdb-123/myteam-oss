# Myteam Android 0.1.2（3）

Android 9 及以上。手机用原生 Java 处理扫码、身份保存、加密中继和 PDF 页面，界面用 APK 内置的 HTML 与系统 WebView 渲染。无需安装 Google Play 服务。使用较新的 Android 系统 WebView。

## 使用

1. Mac 上打开并解锁 Myteam，保持联网和唤醒。在设置的「Myteam 账号」打开手机遥控，显示配对二维码。旧版入口可能叫「配对 iPhone」。
2. 手机上点「扫码配对」，相机权限仅用于本地解码。也可以直接输入二维码下面的 8 位数字。
3. 在 Mac 上核对两边的 6 位数字，确认相同后再允许。现有中继在首次申请瞬间可能显示 iPhone，重新登记后显示 Android，请以确认码为准。
4. 「对话」左上角选择团队或员工，右上角点模型名称可查看额度、切换全员模型和查看 Token 统计。输入时点右上角收起键盘即可恢复模型入口。打开「资料」可切换文献库，点击 PDF 在应用内阅读。「设备」只对 Mac 已授权的手机提供按需桌面快照。
5. 切回前台会自动重连。仅清除本机配对不会撤销 Mac 上的设备授权，需要撤销时在 Mac 设备列表移除。聊天草稿仅在进程中保存。收到发送状态不确定的提示时先核对历史消息，避免重复派单。

当前不含实时桌面视频、键鼠控制、视频附件播放和上传。资料读取遵循 Mac 的权限和传输上限，PDF 整份传输上限为 16 MiB。离线预览只展示样例，不连接团队。

## 本地开发

安装 JDK 17、Android SDK Platform 35、Build Tools 35.0.0 和 Platform Tools。设置 JAVA_HOME 和 ANDROID_HOME，在仓库根目录运行以下命令。

```sh
bash android/build.sh
"$ANDROID_HOME/platform-tools/adb" -d install -r .build/android/Myteam.apk
"$ANDROID_HOME/platform-tools/adb" -d shell am start -n sale.myteam.android/.Main
```

构建从 iPhone 和 website 目录读取本地排版资源。自动下载并校验 ZXing Core 3.5.3（Apache-2.0），可设 ZXING_JAR 和 ZXING_LICENSE 指定本地副本。只向 APK 放入静态资源和代码。首次构建在 ~/.android/myteam-local.jks 创建开发签名，默认密码仅供本地调试。后续覆盖安装使用同一签名，请勿上传密钥。分发构建应自行设置 MYTEAM_ANDROID_KEY 和 MYTEAM_ANDROID_PASSWORD 并安排独立的发布签名。

## 验证

```sh
# Node.js 22.13+ 和 JDK 17，启动仅限回环的临时中继与模拟 Mac
node android/tests/relay.mjs
# Node.js 需能加载 playwright，并已安装 Chrome
node android/tests/phone.cjs
```

前者核对 Java 的密钥协商、确认码、加密派单和回复互通。后者在 320px 和 390px 宽的离线页面检查聊天、收件人、图片、PDF 分片、模型确认和重连。两者均不使用真实账号或团队。
