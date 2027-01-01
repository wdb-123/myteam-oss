# Myteam Android 0.1.25（26）

Android 9 及以上。手机用原生 Java 处理扫码、身份保存、加密中继和 PDF 页面，界面用 APK 内置的 HTML 与系统 WebView 渲染。无需安装 Google Play 服务。使用较新的 Android 系统 WebView。

## 使用

1. Mac 上打开并解锁 Myteam，保持联网和唤醒。在设置的「Myteam 账号」打开手机遥控，显示配对二维码。旧版入口可能叫「配对 iPhone」。
2. 手机上点「扫码配对」，相机权限仅用于本地解码。也可以直接输入二维码下面的 8 位数字。
3. 在 Mac 上核对两边的 6 位数字，确认相同后再允许。现有中继在首次申请瞬间可能显示 iPhone，重新登记后显示 Android，请以确认码为准。
4. 「对话」左上角选择团队或员工，右上角点模型名称可查看额度、切换全员模型和查看 Token 统计。输入时点右上角收起键盘即可恢复模型入口。轻点消息显示复制和更多操作，点空白处收起。选中可重试的失败消息，核对员工后点「重试」。旧版 Mac 只支持核对后重新发送文字，不会重发附件或引用。「设备」只对 Mac 已授权的手机提供按需桌面快照。
5. 切回前台会自动重连。仅清除本机配对不会撤销 Mac 上的设备授权，需要撤销时在 Mac 设备列表移除。聊天草稿仅在进程中保存。收到发送状态不确定的提示时先核对历史消息，避免重复派单。

## 中文解读

Mac 文献库里有中文解读的论文，在列表中标出「解读」，点论文先打开解读。解读按手机字号排版，支持表格、公式和文字示意图，百分比列附带横条便于对比。点右上角「看原文」打开 PDF。手机还没有原文时先下载，完成后自动打开。读过的解读保存在手机上，Mac 离线时也能打开。清除配对时一并移除。

需要 Mac 发送解读，旧版 Mac 不显示「解读」，点论文仍直接打开 PDF。解读通过一条加密消息传输，不占用论文下载通道。超长解读改走文件传输。

## 阅读与批注

PDF 各页上下连续滚动，默认裁掉页边，正文居中按屏幕宽度显示。页边的 arXiv 竖排标记和行号不计入正文，会被裁掉。双栏论文点下方「栏宽」或双击某一栏，放大到该栏宽度，再点「页宽」恢复。双指缩放最大到 6 倍，放大后自动补清晰画面。轻点正文隐藏或恢复工具栏。点页码跳转。阅读位置按 PDF 内容保存。

点「批注」进入批注模式，顶部出现提示条。拖出一个框写笔记或保存重点，点提示条或「完成」退出。轻点框可编辑、删除。右上角「⋯」里的「我的批注」显示数量，点一条跳回原处。批注仅保存在本机，与 PDF 的内容摘要关联。更换版本后分开显示，移除下载再下载同一内容可恢复。清除配对会清除本地批注。

## 点一段看译文

在英文原文 PDF 上轻点一段文字，这段会高亮，旁边弹出中文译文。段落按 PDF 的文字层识别，双栏分开，标题和图注单独成段，含公式、链接的行不翻译。先用手机离线模型（未下载时不会自动下载），没有模型时交给 Mac 自带的系统翻译（需 macOS 26，并在「系统设置 › 通用 › 语言与地区 › 翻译语言」装好英语和简体中文）。两种都不用 AI 额度。已经全文离线翻译过的页面直接取现成译文。

弹窗里可「复制」译文，或点「问 AI」把这段作为上下文提问。轻点图或表时，按图注（Figure、Table、Algorithm 加编号）找出整块图表，裁掉空白后高亮，弹窗显示图注译文，可「放大」铺满屏幕，或「问 AI」把图表截图和图注一起发给 AI。点页面别处或「✕」关闭，滚动时弹窗跟着段落走。批注模式下轻点仍是写笔记。中文译本 PDF 和「看中文」文字视图里不弹译文。

## AI 解读与提问

阅读器底部有两个 AI 入口，都由 Mac 上的研究员完成，使用研究员的 AI 额度。按钮和弹窗会写明是谁。

- 「AI 解读」：研究员在 Mac 上通读整篇原文，写成中文解读，存进 Mac 文献库。首次点按会说明谁来做、用谁的额度，之后一点即发送，不用填表。Mac 没有 PDF 时先从 arXiv 下载。写作过程显示在阅读器顶部的进度条，点进度条进入解读页看实时稿。写完后进度条提示「点这里阅读」。已有解读的论文按钮显示「解读」，点按直接打开，不重复生成。长按或在「⋯」里选「重新解读」，确认后重写一份替换旧解读。研究员回复太短（例如反问）时不覆盖原有解读。也可在「资料」长按论文选「AI 解读」或「重新解读」。需要 Mac 支持手机发起解读，旧版 Mac 会提示更新。
- 「问 AI」：对当前页提问。弹窗里点「讲讲这页」「推导公式」「看懂架构」「怎么复现」中的一项即发送，也可以直接输入问题。回答逐字显示，可以关掉继续阅读，顶部进度条会提示。批注框里点「问 AI」只发送框选区域的截图和批注。回答保存在本机，在「⋯」→「我的提问」中按页查看，可以追问。0.1.20 及以前的带读结果会自动并入「我的提问」。

## 手机离线翻译

在「资料」打开下载好的英文 PDF 原件，点「看中文」→「手机离线翻译」，选「只翻本页」或「翻译全文」。译文按段落排成可滚动的文字，每段下方附原文，打开时定位到当前页。首次使用时按提示下载约 440 MiB 的模型，建议用 Wi-Fi。搭载 SM8650 的 Android 12 及以上设备使用 [Hy-MT3](https://modelscope.cn/models/AngelSlim/Hy-MT3-1.8B-1.25Bit-GGUF)，其他受支持的手机沿用 [Hy-MT2](https://modelscope.cn/models/AngelSlim/Hy-MT2-1.8B-1.25Bit-GGUF)。升级前已有的 Hy-MT2 权重不能直接作为 Hy-MT3 文件使用。离线翻译不上传论文，不用 Mac 的 AI 额度。AI 解读和提问仍由 Mac 执行。

小米 14 首次运行还要预留约 1.2 GB 空间生成加速缓存。GPU 可用时用 OpenCL 转换并校验权重，Hexagon NPU 最多并行翻译 13 段。无法初始化硬件后端时尝试 CPU。加速缓存被系统回收后可由本机权重重建。

全文从当前页开始，换页后在当前批次完成时优先翻新页。关闭阅读器、切到其他应用或锁屏后，全文翻译服务继续运行。服务使用有超时的局部唤醒锁，保持处理器工作而不点亮屏幕。连续翻译会增加耗电。全部任务结束或暂停时释放唤醒锁。点进度行可暂停这篇论文，若系统允许显示通知，通知中的暂停会暂停全部本机全文任务。只翻本页时关闭阅读器会暂停。强行停止应用、系统回收或服务超时后，需重新进入阅读器启动。再次选择翻译可续接已缓存段落。点「看中文 / 看原文」切换，长按「看中文」或在「⋯」的「翻译方式」中重新选择或移除模型。缓存跟随 PDF 内容，系统回收缓存或删除本机下载后需重译。模型单独保存在应用内，不跟随备份。

本机翻译会保护 RMBench、VLA、LaWAM 等论文术语。当译文缺失受保护的关键名称时，保留原段，便于核对。链接、导航和符号行不送翻译，保留原文。原 PDF 和批注不受影响。扫描页、旋转页、部分公式和复杂排版会保留英文。精读请核对原文，尤其是缩写、数字和公式。

## Mac 全文翻译

Android 0.1.13 与 Mac 0.27.45 起，在 PDF 顶栏点「中文」，再点「原文」可回到相同页码和缩放位置。如果 Mac 已有中文版本，选「获取已有译本或查看进度」。新建翻译时选择 AI 并确认，Mac 逐页将可提取的英文正文发给该工具，消耗所选账号的额度。可离开手机阅读界面，Mac 必须保持运行。断线后再点获取即可。没有 Mac 原件时会先获取文献库对应的 arXiv 原文，可能与手机副本版本不同。

Android 0.1.14 和 Mac 0.27.46 起可选择轻量翻译。Mac 从工具实际返回的目录匹配 Codex Mini 或 Nano、Claude Haiku、Cursor Flash 等模型，找不到就停止。模型名不代表套餐实际扣费，使用前请核对账号额度。轻量翻译只用于本次任务，不改变 AI 带读和员工模型。

译本和原件分别下载、批注和删除，点「中文」或「原文」在同一页切换。原文和中文 PDF 单个最大 200 MB（需 Mac 0.27.60 起，旧版 Mac 为 16 MB）。图内文字、公式、参考文献等可能保留原文。扫描件暂不支持。左右对照版可在 Mac 阅读器生成和导出。

## Mac 原件如何传到手机

Mac 0.27.44 及以上和 Android 0.1.12 通过原配对交换加密信令，WebRTC 通过 ICE 协商局域网或跨网路径，使用 DTLS 加密的有序二进制通道。发现公网地址时会访问 Google STUN（stun.l.google.com:19302），不会把论文交给 STUN。实际路径由网络环境决定。无需另配端口。

直连不可达或中断时，从头改走加密中继。每块最多 48,000 字节，最多并发 4 块，按偏移重组。Android 在替换本地副本前核对 Mac 发来的 SHA-256。老 Mac 继续走兼容传输。下载后在文件菜单可查看新版通道与耗时。

## 文献库

「资料」只有一个搜索框，下面依次是「已下载」和 Mac 上的主题分组，分组可折叠。搜索覆盖标题、作者、arXiv 编号和「解读」。标题中的公式按 LaTeX 显示。每行只做一件事：有解读的打开解读，已下载的打开 PDF，其他的开始下载。下载时右侧圆环显示进度，点圆环可取消。长按论文可选择下载 Mac 原件或 arXiv 公开版、另存、重新下载、更换来源和移除。普通报告、成果和聊天附件不进入文献列表。

上次读取的目录保存在手机上，打开「资料」立即显示，后台与 Mac 同步完成后再更新。首次读取时显示占位行。新版 Mac 每页按传输上限尽量多放论文，减少往返。

Mac 还没有 PDF 的公开 arXiv 论文由手机直接向 arxiv.org 请求论文编号，失败时回退到 Mac。公开版可能更新过，也不含个人批注。已下载的论文会标出来源，下载成功才替换本地副本。下载期间使用临时的 Android 数据同步前台服务，队列结束即停止。强行关闭应用会中断未完成的下载。

下载完成的文件可在「已下载」中离线打开。启动时若连接不上 Mac，可点「查看已下载的论文」。本地副本不会自动更新，可在联网时点「重新下载」。移除下载不影响 Mac 原件。清除配对或卸载应用会移除应用内下载，需要保留的文件可先另存。单个文件上限 16 MiB。

当前不含实时桌面视频、键鼠控制、视频附件播放和上传。资料读取遵循 Mac 的权限和传输上限，PDF 整份传输上限为 16 MiB。离线预览只展示样例，不连接团队。

## 本地开发

安装 JDK 17、Android SDK Platform 35、Build Tools 35.0.0 和 Platform Tools。设置 JAVA_HOME 和 ANDROID_HOME。默认含离线引擎，需要 NDK r27d、CMake 3.22+、Ninja 和 Python 3。可用 ANDROID_NDK_HOME 指定 NDK 路径。离线版 APK 适用 arm64-v8a，需支持 ARM 点积指令才显示本机翻译。只需原有 Mac 翻译或要构建其他架构可用 MYTEAM_OFFLINE_MT=0 bash android/build.sh。以下命令在仓库根目录运行。

```sh
bash android/build.sh
"$ANDROID_HOME/platform-tools/adb" -d install -r .build/android/Myteam.apk
"$ANDROID_HOME/platform-tools/adb" -d shell am start -n sale.myteam.android/.Main
```

构建复用 iPhone 的品牌图标与排版资源，按 Mac 的头像编号从 Sources/MyteamApp/Resources 生成 19 个本地头像，切换员工无需另行下载。自动下载并校验 ZXing Core 3.5.3（Apache-2.0），可设 ZXING_JAR 和 ZXING_LICENSE 指定本地副本。只向 APK 放入静态资源和代码。首次构建在 ~/.android/myteam-local.jks 创建开发签名，默认密码仅供本地调试。后续覆盖安装使用同一签名，请勿上传密钥。分发构建应自行设置 MYTEAM_ANDROID_KEY 和 MYTEAM_ANDROID_PASSWORD 并安排独立的发布签名。

模型面板显示剩余额度，15% 及以下用橙色提醒。图标来自 [ChatGPT](https://chatgpt.com/cdn/assets/startup-v2/optimized/assets/favicon-180x180.9e0103ce69.png)、[Cursor](https://cursor.com/marketing-static/icon-192x192-light.png)、[Claude](https://claude.com/icon.png) 官网，仅用于识别相应的服务。三方品牌和图标归各自权利人所有。ChatGPT 图标对应 Myteam 的 Codex 工具。

## 验证

```sh
# Node.js 22.13+ 和 JDK 17，启动仅限回环的临时中继与模拟 Mac
node android/tests/relay.mjs
# Node.js 需能加载 playwright，并已安装 Chrome
node android/tests/phone.cjs
mkdir -p .build/local-test
javac -d .build/local-test android/src/LocalLibrary.java android/tests/LocalLibraryTest.java
java -cp .build/local-test sale.myteam.android.LocalLibraryTest
javac -d .build/local-test android/src/PaperTerms.java android/tests/PaperTermsTest.java
java -cp .build/local-test sale.myteam.android.PaperTermsTest
```

前者核对 Java 的密钥协商、确认码、加密派单和回复互通。后者在 320px 和 390px 宽的离线页面检查聊天、收件人、图片、PDF 分片、模型确认和重连。两者均不使用真实账号或团队。

## 验证手机离线翻译

引擎版本固定在 android/mt/build.sh。使用支持 STQ1_0 的 [llama.cpp 分支](https://github.com/ggml-org/llama.cpp/pull/22836) 和 PDFium。只在模型加载器内兼容原版类型编号，不修改模型。Hy-MT2 下载或 USB 导入校验 461860800 字节和 SHA-256。Hy-MT3 校验 461860960 字节和 SHA-256，转换完成后还会校验 Q4_0 输出的 SHA-256。android/mt/snapdragon.sh 固定使用 [llama.cpp b13793](https://github.com/ggml-org/llama.cpp/releases/tag/b13793) 的 arm64 Snapdragon 库。模型不进 APK。向他人分发前请核对各依赖和模型的授权条件。

测试在专用设备上运行。先安装同签名的应用并准备好模型。测试用英文 PDF 需至少两页，第二页应有可提取的正文。测试会重启应用进程、禁用本次翻译的模型下载、从第二页开始翻译全文，检查每页缓存与排版，并导出第二页 PNG 和逐段对照 JSON。对照文件包含原文和译文，只使用获准的测试论文，核对后删除。

```sh
bash android/tests/mt/build-check.sh
adb="$ANDROID_HOME/platform-tools/adb"
dir=/sdcard/Android/data/sale.myteam.android/files
"$adb" -d install -t -r .build/mt/check.apk
"$adb" -d push sample.pdf "$dir/myteam-qa-sample.pdf"
"$adb" -d shell am instrument -w -r sale.myteam.android.mtcheck/sale.myteam.android.ReaderProbe
"$adb" -d pull "$dir/myteam-qa-result.png" .build/result.png
"$adb" -d pull "$dir/myteam-qa-audit.json" .build/audit.json
"$adb" -d shell rm -f "$dir/myteam-qa-result.png" "$dir/myteam-qa-sample.pdf" "$dir/myteam-qa-audit.json"
"$adb" -d uninstall sale.myteam.android.mtcheck
```

成功时 INSTRUMENTATION_CODE 为 -1，display 给出第二页绘制与提取的文本块数，blocks 汇总全篇，terms 统计每段中保留下来的名称种类数。firstDisplayMs、totalMs、reloadMs 分别为首次显示、整篇翻译和第二页缓存加载的毫秒数。

默认测试只使用临时译文。若希望一并验证关闭阅读器后继续翻译、重开后复用任务，在上面的 `am instrument -w -r` 后加入 `-e retain true`。测试会为这份 PDF 留下尚不存在的译文缓存，已有页面不会被覆盖。检查 `cachedWhileClosed` 和 `sameJob` 是否均为 true，`newCachePages` 为新保留的页数。名称保留率只检查原文中的专名，不能衡量整篇的翻译准确率。

单独复测服务重入可使用 `-e queueTest true`，会在两个临时键上重复发起、接回并暂停翻译，检查同篇复用、两个任务排队、服务处于前台及队列清空。这两个可选测试都需要 Myteam 在前台。若手机拦截测试程序打开窗口，请在 30 秒内启动 Myteam 主界面。

验证切出应用和锁屏时的本机翻译时，使用含足够多英文正文页的测试论文，在上面的 `am instrument -w -r` 后加 `-e backgroundPages 8`。打开 Myteam 后切到系统设置，再锁屏。测试用临时目录从第一页开始翻译，不复用文献缓存。用 `adb logcat -s MTCheck MyteamMT` 核对各页完成时的状态。只有重新读回且可绘制的段数与提取段数一致，才记录该页完成。确认切出后有新页、锁屏后有连续的 `interactive=false locked=true` 完成记录，结束后用 `adb shell dumpsys power` 确认 Myteam:Translation 未占用唤醒锁。此测试单独运行，不同时指定 retain 或 queueTest。
