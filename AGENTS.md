# Margin macOS 维护指南

本指南适用于桌面项目及其子目录。先读 [README](README.md) 的构建步骤和 [架构说明](ARCHITECTURE.md)，再检查当前分支和源码。集成测试会复制应用并使用独立标识，保护真实用户数据。

| 改动 | 入口与回归检查 |
|---|---|
| 窗口、菜单、全局快捷键 | Sources/AppDelegate.swift 和 Sources/Views.swift。核对全屏 Brave、备忘录、焦点恢复、输入法、Esc、窗外关闭、固定上边界和可选择的结果文本。 |
| 讲解与设置 | Sources/Reader.swift、Sources/Ollama.swift、Sources/PartialResult.swift 和 Schema。检查 word、sentence、follow-up、取消、输入上限和最终结构校验。Ollama 保持本机 HTTP 限制；远程 API（Sources/RemoteAPI.swift）只允许 HTTPS 或本机 HTTP，API Key 只存钥匙串。设置新增文案覆盖中英文。 |
| 缓存 | Sources/Store.swift。保留两类缓存独立的 epoch、清理与容量限制。 |
| 语音 | SpeechHelper 与 Sources/Speech.swift。验证美英音、货币、三档语速、缓存命中、停止和空闲释放。检查主程序与 helper 的合计物理内存；设置不能预加载模型。 |
| 构建与资源 | `build.sh` 和 `scripts/prepare-*.sh`。正式产物为 `Margin.app`，Bundle ID 为 `local.margin.App`。固定依赖与校验值，保留许可证，打包后核对嵌套签名和部署目标。 |

运行 `./build.sh`，再运行 Tests/Integration/run.sh。金额测试可将 SpeechHelper/Currency.swift 与 Tests/Currency/main.swift 编译成一个临时可执行文件运行。

使用真实 Ollama 时只使用现有模型。交付说明区分模拟协议、真实推理、实际休眠和跨应用全屏实测；模拟测试不能替代这些实测。修改行为、入口或资源来源时同步更新相关 Markdown。
