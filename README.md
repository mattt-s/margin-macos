# Margin for macOS

Margin 是 Apple Silicon Mac 上的英语阅读助手，支持 macOS 13 及以上版本。在菜单栏点 Margin 图标进入设置，连接本机 Ollama 并选择已安装的聊天模型。使用全局快捷键（默认 Control + Option + M）在指针附近打开输入框。两个版本同时运行时，可以在开发版设置里绑定另一组快捷键。

输入或粘贴英文，Enter 提交，Shift + Enter 换行。单词讲解含词性、词义和三组双语例句，句子讲解含翻译、短语、语法和句型。可以选中文字复制、播放原文或例句发音、在底部继续追问。拖动绿色标题栏移动浮窗，按 Esc、点关闭按钮或窗外收起。

设置窗口可切换界面语言、讲解简繁体、六种美式或英式 Kokoro 音色、语速、空闲时限，分别管理单词和音频缓存。语音可以离线使用。文字讲解需要本机 Ollama 正在运行。

## 构建与试用

在 Apple Silicon Mac 上安装 Xcode 命令行工具和 CMake，从仓库根目录执行：

~~~sh
./build.sh --development
open ".build/Margin Development.app"
~~~

运行 `./build.sh --native` 可以在项目根目录生成 `Margin-Native.app`。这个构建与 `--development` 共用开发版数据。

开发版使用独立的应用标识、快捷键和数据目录。首次构建下载固定版本的原生运行库和原始 Kokoro FP32 权重，并校验 SHA-256。默认保存在 .build/dependencies；也可以通过 MARGIN_NATIVE_DEPS 指向已有下载目录。构建后的应用已包含推理所需资源，可在断网时发音。首次使用 FP32 发音时会重新生成音频，新录音使用独立的缓存键。

运行 `./build.sh` 生成保留原应用标识的 `Margin.app`。升级前退出旧版本，再替换 Applications 里的应用。第一次启动会迁移旧版偏好和兼容的缓存。打包采用本机临时签名。

## 验证

~~~sh
./build.sh --development
codesign --verify --deep --strict ".build/Margin Development.app"
sh Tests/Integration/run.sh
sh Tests/Migration/run.sh
~~~

集成测试会打开独立测试窗口、请求本机模拟 Ollama 并实际播放音频。迁移测试只使用临时创建的旧版数据。架构和维护入口见 [ARCHITECTURE.md](ARCHITECTURE.md) 和 [AGENTS.md](AGENTS.md)。
