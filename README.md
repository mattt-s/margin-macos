# Margin for macOS

Margin 是 Apple Silicon Mac 上的英语阅读助手，支持 macOS 13 及以上版本。在菜单栏点 Margin 图标进入设置，连接本机 Ollama 并选择已安装的聊天模型。使用全局快捷键（默认 Control + Option + M）在指针附近打开输入框。

输入或粘贴英文，Enter 提交，Shift + Enter 换行。输入框使用 macOS 的边输入边检查拼写功能。疑似拼错的词会出现下划线，可右键查看建议，输入内容由你决定是否修改。单词讲解含词性、词义和三组双语例句，句子讲解含翻译、短语、语法和句型。如果模型判断单词可能拼错，会在词义开头提示并给出一个建议拼写。可以选中文字复制、播放原文或例句发音、在底部继续追问。拖动系统标题栏移动浮窗，按 Esc、点关闭按钮或窗外收起。标题栏左侧显示大号衬线斜体 Margin 字标。macOS 26 及以上使用淡蓝色透明 Liquid Glass，右侧保留系统工具栏的设置和关闭按钮，讲解区保留米白底色。设置窗口的连接、快捷键和试听按钮也使用玻璃样式。

设置窗口可切换界面语言、讲解简繁体、六种美式或英式 Kokoro 音色、语速、空闲时限，分别管理单词和音频缓存。语音可以离线使用。文字讲解需要本机 Ollama 正在运行。

## 构建与试用

在 Apple Silicon Mac 上安装 Xcode 命令行工具和 CMake，从仓库根目录执行：

~~~sh
./build.sh
~~~

构建生成项目根目录的 `Margin.app`，可以直接打开。也可以退出 Margin 后，将应用移到 `/Applications`。首次构建下载固定版本的原生运行库和原始 Kokoro FP32 权重，并校验 SHA-256。默认依赖目录为 `.build/dependencies`，可通过 `MARGIN_NATIVE_DEPS` 指定已有下载目录。

原生版使用独立的应用标识和数据目录。首次打开时，在设置中选择本机 Ollama 模型和快捷键。应用包含离线发音所需资源，构建使用本机临时签名。

## 本机数据与卸载

正式应用的 Bundle ID 是 `local.margin.App`。

| 数据 | 位置 |
|---|---|
| 设置和全局快捷键 | `~/Library/Preferences/local.margin.App.plist` |
| 单词讲解和语音缓存 | `~/Library/Application Support/local.margin.App/cache.sqlite` |

只想清理缓存时，可在 Margin 设置中分别清空单词缓存和语音缓存。卸载时先退出 Margin，再将 `Margin.app` 移到废纸篓。若也要删除设置和缓存，可删除上表中的偏好文件和整个 `~/Library/Application Support/local.margin.App/` 目录。Ollama 的模型由 Ollama 单独管理。

## 验证

~~~sh
./build.sh
codesign --verify --deep --strict Margin.app
sh Tests/Integration/run.sh
~~~

集成测试会打开独立测试窗口、请求本机模拟 Ollama 并实际播放音频。架构和维护入口见 [ARCHITECTURE.md](ARCHITECTURE.md) 和 [AGENTS.md](AGENTS.md)。
