# Margin for macOS 项目维护指南

本指南适用于桌面项目根目录及子目录。先读 [README](README.md) 了解用户操作，再读 [架构说明](ARCHITECTURE.md) 确认目标功能的入口。以当前源码、[Info.plist](Info.plist) 和 [构建脚本](build.sh) 为准。

## 按任务选择入口

| 改动 | 先读 |
|---|---|
| 全局快捷键、全屏浮窗、焦点、窗外关闭、原生播放、系统唤醒 | [main.swift](Sources/main.swift) |
| 本机资源加载、端口和文件访问边界 | [AssetServer.swift](Sources/AssetServer.swift) |
| 卡片布局、键盘操作、流式展示与追问 | [Panel.html](Resources/Panel.html)、[panel.js](Resources/panel.js) |
| 分词分类、请求调度、模型交互 | [shared.js](Resources/shared.js)、[runtime.js](Resources/runtime.js)、[ollama.js](Resources/ollama.js) |
| 设置与中英文文案 | [options.html](Resources/options.html)、[options.js](Resources/options.js)、[settings-extras.js](Resources/settings-extras.js)、[settings-i18n.js](Resources/settings-i18n.js) |
| 发音、缓存、时长配置 | [speech.js](Resources/speech.js)、[speech-config.js](Resources/speech-config.js)、[cache.js](Resources/cache.js)、[model-idle.js](Resources/model-idle.js) |

## 编辑约定

- 桌面入口只保留一个用户可配置的全局快捷键。保留输入框初始焦点、输入法组词时的 Enter 行为、右上角关闭、窗外点击和 Esc。调整窗口尺寸时保留上边界以及屏幕底部的可用空间。
- 针对桌面行为编辑本项目的 Sources 或 Resources。应用包是构建产物。桌面 HTML 中的 CSS 直接解析：空白占位符使用 CSS 转义，复制 JavaScript 模板中的双重转义会在 Listen 下方显示字面字符。
- 保留本机 HTTP 地址校验、资源服务的回环绑定、导航限制和主 frame 消息检查。用文本节点展示用户输入和模型输出。修改桥接消息时同步检查 Swift 和 JavaScript 两端。
- 保留单词缓存键、音频缓存键和 epoch 写入保护。修改持久化格式时明确处理旧数据。改变应用标识、端口保存方式或 WebKit 存储来源可能影响已有偏好与缓存的可见性。
- 设置项同步考虑简体中文和英文界面；讲解简繁体由独立设置控制。Kokoro 与 Ollama 共用时长，分别遵循桌面唤醒复查和 Ollama 的 keep_alive 机制。
- 维护打包资源时，保留模型、音色、ONNX 运行库及许可。修改 Worker 内部逻辑应从其上游源码重新生成 bundle，详见[架构说明](ARCHITECTURE.md)。查源码时可用 `rg --files Sources Resources -g '!*.bundle.js' -g '!models/**' -g '!ort/**'`，或直接指定目标文件。

## 构建与验证

从项目根目录运行：

```sh
./build.sh
codesign --verify --strict "Margin Demo.app"
```

构建需要 Apple Silicon 目标的 Swift 工具链和 macOS SDK。更新后退出旧菜单栏进程，再打开新构建。桌面目录目前没有独立的自动化测试套件；扩展的 npm 测试覆盖不了 AppKit、WebKit 与原生播放之间的交互。

| 改动范围 | 有效的验证 |
|---|---|
| 快捷键与窗口 | 分别在全屏 Brave 和备忘录唤起，直接输入，验证 Esc、关闭按钮及点窗外后焦点回到原应用。靠近屏幕底部显示长结果，观察顶部位置和内部滚动。 |
| 讲解与追问 | 在独立测试配置选择已安装的模型，检查单词、重复单词缓存命中、句子流式输出和追问。生成中关闭后再打开，确认旧结果不会覆盖新卡片。 |
| 发音与空闲 | 用未缓存文本检查生成和播放，再次播放检查缓存命中。分别在生成中和播放中按 Stop。用 0.5 分钟检查空闲释放；声称跨休眠通过时，记录实际合盖与唤醒结果。 |
| 设置与缓存 | 切换语言、音色、语速和简繁体，重开应用检查持久化。用测试数据分别检查文字与音频清理；在途请求结束后复查已清理条目。 |
| 资源服务与桥接 | 检查重启后的模型与偏好仍可见，本机资源正常加载。变更访问控制时验证错误 Host、路径令牌或越界路径遭拒。 |

测试数据与用户日常配置隔离。交付时记录实际运行过的构建和验证，区分代码检查、真实模型推理和全屏实测。影响用户操作的改动同步更新 README；涉及进程职责、数据路径或资源来源时同步更新 ARCHITECTURE。
