# Margin for macOS

打开 `Margin.app`，点击菜单栏的 Margin 图标，从 **设置** 中 选择本机 Ollama 中已安装的聊天模型。使用全局快捷键（默认 Control + Option + M）打开输入框，可直接按 Command + V 粘贴文本。Enter 提交，Shift + Enter 换行，Esc、右上角关闭按钮或点击窗外收起。拖动浅绿色标题栏或 Margin 标题可以移动浮窗。设置页只提供一个全局快捷键。

## 讲解与发音

单词讲解包括中文词义、词性和三个双语例句。短语和句子每次重新生成翻译、结构和语法。结果卡支持流式显示、追问和停止发音。选中讲解或例句后，按 Command + C 即可复制。设置页可切换中英文界面、讲解简繁体、六种 Kokoro 英语音色与三档语速，分别管理文字与发音缓存。

Kokoro 使用应用内置模型生成 WAV，由 AVAudioPlayer 播放。语音 Worker 在播放结束后进入空闲状态。AppKit 定时器和系统唤醒通知均会复查当前截止时间。空闲时间默认 5 分钟，最短 30 秒，也会作为下一次 Ollama 推理的 keep_alive。桌面版的设置和缓存独立于浏览器扩展。

## 构建

在 Apple Silicon Mac 上安装 Xcode 或命令行工具后运行 `./build.sh`。首次构建会从固定的上游版本下载约 418 MB 的 Kokoro 权重并校验 SHA-256。之后构建复用已校验的本地文件。Swift 源码位于 `Sources/`，界面、推理脚本、固定版本的 Kokoro 模型、音色及 ONNX 浏览器运行库位于 `Resources/`。构建将本地资源一起打包并进行本机临时签名。

AppKit 管理全屏浮窗、快捷键、设置窗口与音频播放。内置的只读 HTTP 服务仅监听 127.0.0.1，以稳定的本机来源向 WebKit 提供随包资源；设置与缓存保存在该应用的 WebKit 数据存储中。Ollama 请求仅允许使用 localhost 或 127.0.0.1 上的 HTTP 服务。
