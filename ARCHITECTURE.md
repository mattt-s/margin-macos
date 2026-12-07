# Margin for macOS 架构

## 窗口与输入

启动入口在 [main.swift](Sources/main.swift)。[AppDelegate](Sources/AppDelegate.swift) 使用 AppKit 菜单栏、Carbon 全局快捷键和可成为 key window 的非激活 NSPanel。浮窗加入其他应用的全屏空间。AppKit 处理原生窗口拖动、窗外点击和 Esc，保留输入法组词时的键盘行为。

[Views.swift](Sources/Views.swift) 使用 SwiftUI 展示浮窗和设置；主输入框使用 NSTextView，开启 macOS 连续拼写检查并关闭自动纠正。单个英文词停顿输入后，会补查光标所在词。窗口初始位置由鼠标所在屏幕决定。浮窗使用有标题栏的 NSPanel 和原生 NSToolbar，系统直接处理标题栏命中和拖动，标题栏透明，底层 AppKit 视图承载 27 点衬线斜体字标。macOS 26 及以上使用 带淡蓝色 tint 的 clear 样式 NSGlassEffectView，较早系统使用 NSVisualEffectView。SwiftUI 正文从 contentLayoutGuide 顶部开始，覆盖玻璃下沿的两个圆角，使标题栏与正文平直接合。macOS 26 及以上的设置窗口使用玻璃操作按钮。结果内容报告高度，原生窗口保持上边界，受屏幕底部和最大高度限制，长内容在内部滚动。

## 讲解与设置

[Reader](Sources/Reader.swift) 管理一次讲解及其追问。关闭或重新打开会取消旧任务，请求标识阻止迟到的回调覆盖新内容。只把输入的文本发给本机 Ollama。单词规范化后复用缓存；短语和句子重新分析。追问附带原文、完整讲解和最近三轮成功对话。

[Ollama.swift](Sources/Ollama.swift) 使用 URLSession，只允许本机 HTTP 和固定接口，拒绝重定向。模型能力和 thinking 取值来自 /api/show。聊天按 NDJSON 读取；[PartialResult.swift](Sources/PartialResult.swift) 从 JSON 前缀提取可展示的字段。最终结果按模式、必要字段、例句数量等单独校验。结构通过不能保证内容质量。真实聊天请求使用当前空闲设置计算 keep_alive，缓存命中不会延长 Ollama 驻留。

应用使用包内声明的标识 `local.margin.App`。UserDefaults 保存在 `~/Library/Preferences/local.margin.App.plist`，其中 `nativePreferences` 保存设置，`shortcut` 保存快捷键。[Store.swift](Sources/Store.swift) 使用 `~/Library/Application Support/local.margin.App/cache.sqlite` 保存单词与 WAV。每类最多 500 条；按访问顺序、期限和容量淘汰，设置显示最新 10 条。清理或改变策略会使旧的在途写入失效。

## 原生发音

1. [Speech.swift](Sources/Speech.swift) 首先查询 WAV 缓存。命中直接交给 AVAudioPlayer。
2. 未命中时启动随包的 MarginSpeech 子进程。请求通过 stdin 逐行发送 JSON，包括 UUID、文本、音色和语速。子进程在专用临时目录写 WAV，通过 stdout 返回对应 UUID。一次只执行一个任务。
3. [原生 helper](SpeechHelper/main.swift) 用 eSpeak NG 在本地把文本转换成音素，再用 Kokoro tokenizer 词表生成 token。Swift 从选定音色向量中取对应行，将 token、音色和语速送入 ONNX Runtime 的 CPU 会话，使用原始 Kokoro FP32 权重。金额在生成音素前展开。缓存键包含模型版本、文本、音色和语速。
4. 生成中按 Stop 会终止子进程，播放中按 Stop 停止播放器。播放结束后按设置保留 helper，默认 5 分钟、最短 30 秒。一次性定时器与系统唤醒通知复查截止时间。结果按任务及进程身份匹配，防止过期回调影响下一次播放。

## 构建

[build.sh](build.sh) 针对 arm64、macOS 13 编译原生主程序和语音子进程。产物为项目根目录的 `Margin.app`。默认依赖目录为 `.build/dependencies`，依赖和权重的固定来源及校验值位于 `scripts/`。
