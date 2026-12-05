# Margin for macOS 架构

## 窗口与输入

启动入口在 [main.swift](Sources/main.swift)。[AppDelegate](Sources/AppDelegate.swift) 使用 AppKit 菜单栏、Carbon 全局快捷键和可成为 key window 的非激活 NSPanel。浮窗加入其他应用的全屏空间。AppKit 处理原生窗口拖动、窗外点击和 Esc，保留输入法组词时的键盘行为。

[Views.swift](Sources/Views.swift) 使用 SwiftUI 展示浮窗和设置；主输入框使用 NSTextView。窗口初始位置由鼠标所在屏幕决定。结果内容报告高度，原生窗口保持上边界，受屏幕底部和最大高度限制，长内容在内部滚动。

## 讲解与设置

[Reader](Sources/Reader.swift) 管理一次讲解及其追问。关闭或重新打开会取消旧任务，请求标识阻止迟到的回调覆盖新内容。只把输入的文本发给本机 Ollama。单词规范化后复用缓存；短语和句子重新分析。追问附带原文、完整讲解和最近三轮成功对话。

[Ollama.swift](Sources/Ollama.swift) 使用 URLSession，只允许本机 HTTP 和固定接口，拒绝重定向。模型能力和 thinking 取值来自 /api/show。聊天按 NDJSON 读取；[PartialResult.swift](Sources/PartialResult.swift) 从 JSON 前缀提取可展示的字段。最终结果按模式、必要字段、例句数量等单独校验。结构通过不能保证内容质量。真实聊天请求使用当前空闲设置计算 keep_alive，缓存命中不会延长 Ollama 驻留。

原生设置写入 UserDefaults。历史快捷键的键名和正式版标识保持兼容。[Store.swift](Sources/Store.swift) 在应用 Application Support 子目录中使用 SQLite 保存单词与 WAV。每类最多 500 条；按访问顺序、期限和容量淘汰，设置显示最新 10 条。清理或改变策略会使旧的在途写入失效。

## 原生发音

1. [Speech.swift](Sources/Speech.swift) 首先查询 WAV 缓存。命中直接交给 AVAudioPlayer。
2. 未命中时启动随包的 MarginSpeech 子进程。请求通过 stdin 逐行发送 JSON，包括 UUID、文本、音色和语速。子进程在专用临时目录写 WAV，通过 stdout 返回对应 UUID。一次只执行一个任务。
3. [原生 helper](SpeechHelper/main.swift) 用 eSpeak NG 在本地把文本转换成音素，再用旧版 tokenizer 词表生成 token。Swift 从选定音色向量中取对应行，将 token、音色和语速送入 ONNX Runtime 的 CPU 会话，使用原 WebKit 版的 Kokoro FP32 权重。金额在生成音素前展开。新的 FP32 缓存键使旧版录音保留到过期，同时避免用它们替代新的合成结果。
4. 生成中按 Stop 会终止子进程，播放中按 Stop 停止播放器。播放结束后按设置保留 helper，默认 5 分钟、最短 30 秒。一次性定时器与系统唤醒通知复查截止时间。结果按任务及进程身份匹配，防止过期回调影响下一次播放。

## 旧数据与构建

正式版检测旧版保存的 assetPort。首次升级才加载独立的 [迁移组件](Legacy/Importer.swift)，在原来的回环来源读取 WebKit localStorage 和 IndexedDB。偏好、策略和有效缓存迁入原生存储，缓存事务可重试；成功后记录完成标记。读取失败提示重启重试。迁移组件结束时释放资源服务。常规启动、设置、讲解和语音都使用原生代码。Resources 下的历史 Web 文件用于旧版本对照测试，不进入新应用。

[build.sh](build.sh) 针对 arm64、macOS 13 编译主程序、语音子进程和迁移组件。模型与动态库固定来源及校验值在 [prepare-native.sh](scripts/prepare-native.sh)。主程序和语音子进程均独立于 WebKit；迁移动态库单独链接 WebKit。发布前验证完整签名、模型许可、第三方许可和发行渠道要求。
