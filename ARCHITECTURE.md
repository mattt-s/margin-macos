# Margin for macOS 架构说明

Margin 是 Apple Silicon 上的菜单栏应用。用户按一个全局快捷键，在鼠标附近输入英文；本机 Ollama 提供中文讲解，应用内置的 Kokoro 提供英语发音。浏览器扩展和桌面版分别构建、发布及保存数据。安装和常用操作见 [README](README.md)，修改与验证流程见 [维护指南](AGENTS.md)。

## 窗口、WebKit 与本机通信

| 组件 | 职责 |
|---|---|
| [AppKit 入口](Sources/main.swift) | 注册全局快捷键，管理菜单栏、设置窗口与浮窗，接收 WebKit 消息，调度空闲复查和原生音频播放。 |
| [资源服务](Sources/AssetServer.swift) | 只监听 127.0.0.1，以 GET/HEAD 提供包内文件。校验 Host 和每次启动生成的路径令牌，拒绝父目录路径。 |
| [浮窗界面](Resources/Panel.html) 和 [交互逻辑](Resources/panel.js) | 输入、提交、流式结果、例句发音、追问及取消。 |
| [桌面运行时](Resources/runtime.js) | 处理设置命令、讲解请求、缓存与发音，连接 JavaScript 和原生层。 |

应用启动后创建一个 WKWebView。浮窗和设置窗口共用这个视图，设置页通过同源 iframe 调用桌面运行时。主文档通过名为 `panel` 的消息通道请求调整窗口、打开快捷键设置或播放 WAV。原生端检查消息所属的主 frame 及文档路径。资源服务和 Ollama 使用独立端口，前者只负责应用资源。

默认快捷键是 Control + Option + M。浮窗使用可接收键盘输入的非激活 NSPanel，并配置跨 Space 和加入其他应用全屏空间的行为。窗口以指针所在屏幕的可见区域为界。浅绿色标题栏禁用文字选择，除按钮外的区域通过主文档桥接触发 AppKit 原生窗口拖动。结果区支持文字选择与复制。内容更新时保持顶部位置，达到可用高度后在结果区滚动。关闭按钮、Esc 和窗外点击均可收起浮窗；关闭时取消本次讲解并清理浮窗发音状态。

## 从输入到讲解

1. Enter 提交，Shift + Enter 换行。[输入校验](Resources/shared.js) 去除首尾空白，限制为 3,000 个 UTF-16 代码单元，并自动区分单词和句段。
2. 单词先规范化，再按规范词形、模型、讲解简繁体和 Ollama 地址读取文字缓存。命中后直接展示。短语和句子每次重新请求。
3. [Ollama 客户端](Resources/ollama.js) 通过本机 HTTP 的 `/api/tags` 发现模型，通过 `/api/show` 检查能力，再向 `/api/chat` 提交带输出结构的请求。客户端逐行解析 NDJSON，将中间结果交给浮窗，完成结构校验后才返回最终讲解。
4. 追问带上原文、已经展示的讲解和最多三轮成功问答。历史保存在当前卡片内。新请求和关闭操作通过 AbortController 取消旧请求。模型输出通过文本节点展示；结构校验只能检查字段和格式，讲解内容仍可能出错。

## 发音、播放和空闲释放

[发音调度](Resources/speech.js) 同时服务设置页试听、原文和例句。每次发音先按模型标识、修订号、规范化文本、音色和语速查询音频缓存。命中时直接播放 WAV。未命中时创建专用 Worker，使用包内模型和音色合成采样，再由 [音频编码](Resources/audio.js) 生成 WAV，以 ArrayBuffer 写入 IndexedDB。桌面桥接将 WAV 字节以 Base64 传给 AVAudioPlayer，播放完成或失败后按请求 ID 回报。开始新发音会停止旧任务。

Kokoro 与 Ollama 共用一个时长设置，默认 5 分钟，范围 0.5 至 1440 分钟，精度为 0.1 分钟。两者的释放由不同组件执行。

| | 空闲期限与释放 |
|---|---|
| Kokoro | 播放结束或停止后记录空闲起点。Swift 根据 JavaScript 提供的截止时间安排一次性 Timer；收到 macOS 唤醒通知时也会复查。只有已到期且当前空闲才终止 Worker。生成中按 Stop 会直接终止生成用的 Worker。 |
| Ollama | 每次真实聊天请求带上以秒表示的 `keep_alive`，由本机 Ollama 管理驻留。保存新时长从下一次请求生效。文字缓存命中不会续期。 |

设置里的语音加载状态表示 Worker 是否存在。判断某次播放是否结束，应查看播放回调；评估整个进程的物理内存则需要系统测量。

## 设置与持久化

| 位置 | 数据及维护影响 |
|---|---|
| UserDefaults | 保存全局快捷键和资源服务端口。稳定的回环端口使 WebKit 在重启后继续使用同一来源的数据。 |
| WebKit localStorage | `preferences` 保存启用状态、本机地址、模型、界面语言、讲解简繁体、音色、语速和空闲时长。[设置页](Resources/options.html) 与浮窗读取同一组偏好。 |
| WebKit IndexedDB | [缓存实现](Resources/cache.js) 管理 `margin-cache-v1`（schema 2）。文字默认 7 天、8 MB，音频默认 30 天、128 MB，每类最多 500 条。清除、删除和策略变更使用 epoch 阻止在途请求写回过期数据。 |
| 应用包 Resources | 模型、音色、ONNX 运行库和 [第三方许可](Resources/THIRD_PARTY_LICENSES.txt) 随包分发。清理学习缓存保留这些资源。 |

## 构建和资源来源

[build.sh](build.sh) 从本目录编译 Swift，将 Resources 复制到应用包的 `Contents/Resources/web`，再进行本机临时签名并校验。[Info.plist](Info.plist) 和构建目标均声明 macOS 13，编译架构为 arm64。这是部署目标；已有桌面端运行验证使用的是 macOS 27.3。

桌面项目保有自己的 Ollama 客户端、界面和发音调度源码。Kokoro Worker 以预构建的 `Resources/speech-worker.bundle.js` 交付。需要修改 Worker 内部合成逻辑时，源入口和打包步骤目前维护在扩展项目的 `extension/speech-worker.js` 和 `scripts/build.mjs`。日常桌面应用构建直接使用随包资源。
