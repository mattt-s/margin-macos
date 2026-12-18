# Margin for macOS 架构

## 窗口与输入

启动入口在 [main.swift](Sources/main.swift)。[AppDelegate](Sources/AppDelegate.swift) 使用 AppKit 菜单栏、Carbon 全局快捷键和可成为 key window 的非激活 NSPanel。每日学习和设置窗口显式启用 fullScreenPrimary，由系统绿色按钮切换原生全屏。Margin 平时是无 Dock 图标的 accessory 应用，没有自己的菜单栏。每日学习、设置或快捷键窗口打开（含最小化）时，AppDelegate.updatePresence 切换为 regular 并装上主菜单（设置、每日学习、隐藏、退出、编辑和窗口菜单），左上角菜单栏显示 Margin 的菜单，全屏时鼠标移到顶部也会显示菜单栏和标题栏；这些窗口都关闭后恢复 accessory 并清空主菜单。只开输入浮窗时保持 accessory。切换在窗口显示之后进行，先切换再激活会让窗口拿不到焦点。可用 `MARGIN_TEST=fullscreen sh Tests/Integration/run.sh` 验证进入和退出全屏通知、窗口状态、尺寸恢复、菜单栏归属及激活策略切换。浮窗加入其他应用的全屏空间。StudyWindow、SettingsWindow 与 InputPanel 共用 handleWindowShortcut 处理 ⌘W，前两个窗口还响应 ⌘M。InputPanel 隐藏左上角三个原生窗口按钮，保留右侧工具栏。可用 `MARGIN_TEST=window-keys sh Tests/Integration/run.sh` 单独验证。AppKit 处理原生窗口拖动、窗外点击和 Esc，保留输入法组词时的键盘行为。

[Views.swift](Sources/Views.swift) 使用 SwiftUI 展示浮窗和设置；全局快捷键在打开浮窗时读取一次通用剪贴板的纯文本，菜单入口打开空输入框。新建的主输入框获得焦点后全选文本，按 Enter 提交。主输入框使用 NSTextView，开启 macOS 连续拼写检查并关闭自动纠正。单个英文词停顿输入后，会补查光标所在词。窗口初始位置由鼠标所在屏幕决定。浮窗使用有标题栏的 NSPanel 和原生 NSToolbar，系统直接处理标题栏命中和拖动，标题栏透明，底层 AppKit 视图承载 27 点衬线斜体字标。macOS 26 及以上使用 带淡蓝色 tint 的 clear 样式 NSGlassEffectView，较早系统使用 NSVisualEffectView。SwiftUI 正文从 contentLayoutGuide 顶部开始，覆盖玻璃下沿的两个圆角，使标题栏与正文平直接合。macOS 26 及以上的设置窗口使用玻璃操作按钮。结果内容报告高度，原生窗口保持上边界，受屏幕底部和最大高度限制，长内容在内部滚动。

## 讲解与设置

[Reader](Sources/Reader.swift) 管理一次讲解及其追问。关闭或重新打开会取消旧任务，请求标识阻止迟到的回调覆盖新内容。只把输入的文本发给所选模型服务：本机 Ollama，或用户在设置中配置的远程 API。单词规范化后复用缓存；短语和句子重新分析。追问附带原文、完整讲解和最近三轮成功对话。

[Ollama.swift](Sources/Ollama.swift) 使用 URLSession，只允许本机 HTTP 和固定接口，拒绝重定向。模型能力和 thinking 取值来自 /api/show。聊天按 NDJSON 读取；[PartialResult.swift](Sources/PartialResult.swift) 从 JSON 前缀提取可展示的字段。最终结果按模式、必要字段、例句数量等单独校验。结构通过不能保证内容质量。Reader 初始化时用旧版 speechIdleMinutes 补齐缺失的 ollamaIdleMinutes，之后分别更新两个引擎的截止时间。外部聊天按 Ollama 空闲设置传 keep_alive。内置聊天传 -1，由 BuiltinEngine.usingEngine 对进行中的请求计数，最后一个推理完成后独立计时。缓存命中不延长驻留。下载等操作占用服务期间暂缓退出，设置变化、唤醒时复查截止时间。内置服务和 Kokoro helper 分别使用 proc_pid_rusage 统计进程及子进程物理内存，「模型加载管理」每秒刷新，不预加载模型。

[RemoteAPI.swift](Sources/RemoteAPI.swift) 实现远程 API。Ollama.performChat 生成与本机相同的提示词，远程模式跳过 /api/show，改由 RemoteAPI 按 OpenAI Chat Completions（Bearer）或 Anthropic Messages（x-api-key、anthropic-version）发送并读取 SSE。需要 JSON 时 OpenAI 兼容接口附带 `response_format: json_object`，所有协议都在提示词中给出 Schema，返回后截取首尾花括号之间的对象，预览从第一个花括号开始，最终仍由原有校验把关。RemoteAPI.thinkingOptions 按地址决定思考参数，remoteThinking 缺省为关闭：百炼用 enable_thinking，api.openai.com 和 Gemini 在关闭时用 reasoning_effort: none，Anthropic 仅在开启时附带 thinking 并省略 temperature，其他兼容地址不发送。服务拒绝 temperature、JSON 模式或思考参数（HTTP 400）时去掉这些可选项重试一次。设置页的模型搜索使用 RemoteAPI.filter：先列子串命中，再列按顺序包含查询字母的名称，忽略大小写和分隔符。api.openai.com 使用 max_completion_tokens，其他服务使用 max_tokens。连续同角色消息会合并，满足 Anthropic 的交替要求。地址只接受 HTTPS，或指向本机的 HTTP，拒绝重定向、凭据、查询和片段。API Key 存在登录钥匙串，service 为 Bundle ID 加 `.remote-api`，account 为规范化后的接口地址，因此 Key 只会发给保存时的地址，集成测试的独立 Bundle ID 也不会读到真实 Key。Preferences 新增的远程字段均为可选值，旧偏好可以照常解码；remoteBases 和 remoteModels 按服务商记住地址和模型。缓存来源标识为 `remote:协议:地址`。用 `MARGIN_TEST=remote-api sh Tests/Integration/run.sh` 对模拟的两种协议验证列表、流式解析、错误提示、钥匙串和引擎切换。

[ModelManager.swift](Sources/ModelManager.swift) 管理模型选择和内置服务。旧偏好缺少 builtIn 时先查外部 /api/tags，保留已有连接。内置模式按需启动随包的 ollama serve，使用独立 HOME、OLLAMA_MODELS 和动态回环端口，关闭云推理，限制并行和已加载模型数为 1。列表刷新只读取标签。切换到外部或退出时只终止自己启动的子进程。内置缓存键使用稳定的模型来源标识，外部继续使用原地址。

下载通过内置 /api/pull 流按 digest 累计已知层大小和进度，速度基于单调时钟采样。删除只调用内置 /api/delete。模型独立于学习数据目录。已有默认目录下的 qwen3.5:4b 时，可运行 `MARGIN_TEST=engine sh Tests/Integration/run.sh`，在临时副本中验证真实内置推理、删除测试别名和切换，并用模拟流验证进度、速度与错误。

[ModelStorage.swift](Sources/ModelStorage.swift) 管理内置模型目录和文件总大小。用户选择的内置路径以 internalModelFolder 独立保存。迁移先停止内置服务，复制模型库文件到目标磁盘临时目录，兼容 manifests 和 manifests-v2，保留指向库内 blob 的相对清单链接。逐文件检查 SHA-256，在新目录启动引擎并核对模型列表后再清理原文件。GGUF 导入分块计算 SHA-256，通过本机 /api/blobs 和 /api/create 创建模型，禁止重定向。运行 `MARGIN_TEST=model-storage sh Tests/Integration/run.sh` 使用已有 qwen3.5:4b 的隔离副本测试导入、重名、迁移、恢复、推理与清理。

应用使用包内声明的标识 `local.margin.App`。UserDefaults 保存在 `~/Library/Preferences/local.margin.App.plist`，其中 `nativePreferences` 保存设置，`shortcut` 保存快捷键。设置中的 dataFolder 统一指定数据目录，兼容旧 studyFolder。首次选择时，[Store.swift](Sources/Store.swift) 通过 SQLite ATTACH 将默认库 `~/Library/Application Support/local.margin.App/cache.sqlite` 的记录复制到所选目录的 `PopupCache/cache.sqlite`，保留目标库同键记录。切换目录时复用 CacheStore 对象，替换连接并递增两类 epoch，StudyBook 监听目录变化重新加载对应日期列表。每类最多 500 条；按访问顺序、期限和容量淘汰，设置的缓存页按类别查询条数及 payload 总字节数。清理或改变策略会使旧的在途写入失效。

## 每日学习

[每日学习设计稿](Design/Daily-V1/) 包含四个页面和视觉规范。构建时由 SwiftUI 和 AppKit 绘制界面。调整交互后可在构建完成后按改动范围选择测试，例如 `MARGIN_TEST=analysis-reveal sh Tests/Integration/run.sh`。

| MARGIN_TEST | 检查内容 |
|---|---|
| `window-keys` | 启动和重新打开学习窗口，设置、学习与输入窗口的快捷键 |
| `vocabulary-clicks` | 单击解析、双击编辑、输入法组词、回车保存、追加第二条例句和用例句删除按钮删掉一条 |
| `analysis-reveal` | 选中内容被遮挡时自动滚动，已可见时保持位置，检查半高限制和跨启动恢复 |
| `study-feedback` | 流式预览和旧解析的空行处理、缓存命中与重新解析 |
| `expression-wrap` | 在宽窄两种窗口中显示长例句，可配合 `MARGIN_STUDY_PREVIEW` 输出截图人工核对 |
| `expression-audio` | 点击英文例句的朗读按钮，检查首次合成、停止和缓存重播 |

这些测试使用独立应用标识和临时学习目录。涉及文字推理的上述测试使用本机模拟服务，例句朗读使用打包的语音引擎。

[StudyTheme.swift](Sources/StudyTheme.swift) 定义山岚蓝配色、按钮样式、日期行与原生 Canvas 插画。用 `MARGIN_TEST=study-design sh Tests/Integration/run.sh` 检查四页原生布局、短文播放、选词解析和词表滚动。设置 MARGIN_STUDY_PREVIEW 为输出路径前缀可导出各页快照。表达的 translation 字段兼容旧数据，原句链接通过文本区间定位。

[StudyView.swift](Sources/StudyView.swift) 在启动、再次打开应用或选择菜单栏「每日学习」时通过 showStudy 复用同一个窗口，在可调整大小的 NSWindow 中显示日期侧栏和学习页面。[Study.swift](Sources/Study.swift) 管理按日期存储的 JSON、HTML 阅读副本和独立的 Ollama 请求任务。切换日期、目录或关闭窗口会取消请求和学习播放。今日按钮和新建日历调用 createOrOpen，使用本地日期，打开已有文件或按日期降序插入。日期搜索按前缀筛选列表。回车与搜索日历共用 findDate，严格校验本地日期后只打开已有表格。可用 `MARGIN_TEST=date-search sh Tests/Integration/run.sh` 单独验证。单词搜索不用数据库：首次输入时 loadWordIndex 在后台只解码各 .margin.json 的 entries，存入 StudyBook.wordIndex，之后 save 和 deleteDay 同步更新，切换目录时清空。搜索框清空后 scheduleWordIndexRelease 按 Preferences.wordIndexMinutes（默认 1 分钟，设置「其他」页）倒计时调用 releaseWordIndex，搜索框再有内容时 holdWordIndex 取消倒计时。datesContaining 按单词和例句子串匹配，侧栏取它与日期前缀筛选的交集。点日期卡由 openMatch 打开表格并生成 WordReveal，VocabularyTable 等表格取得真实宽度和行高后把该行滚到中间，行内用 StudyBook.highlighted 给匹配文字加黄色背景，只有匹配的行带 highlight，其余行的 Props 不变、不重绘。全屏时侧栏搜索框若保持焦点，SwiftUI 每帧刷新焦点状态并带动整窗重新布局，因此 VocabularyTable 在 willStartLiveScroll 时让表格外的文本框退出输入状态。行内的 NSHostingView 在 macOS 13.3 以上设置 safeAreaRegions = []，全屏时顶部安全区不为零，否则每次滚动每一行都要重算安全区。全屏或显示侧栏时窗口按钮不在标题区上方，日期标题离顶部 12 点，否则 30 点。可用 `MARGIN_TEST=word-search sh Tests/Integration/run.sh` 单独验证。词条按添加顺序追加到 entries，StudyView 仅调整列表显示顺序；在某词下方插入时由 VocabularyOrder.index(below:in:) 换算存储位置，「最新在前」插到锚点之前、「最早在前」插到锚点之后，AppStorage 的 vocabularyOrder 记住排序偏好。手动添加成功后，VocabularyTable 按新词条 ID 调用 scrollRowToVisible 定位。可用 `MARGIN_TEST=vocabulary-scroll sh Tests/Integration/run.sh` 验证长列表连续添加。可用 `MARGIN_TEST=vocabulary-order sh Tests/Integration/run.sh` 单独验证。VocabularyRow 在原位复用 LookupInput，组词期间由输入法处理回车。单词、词组和例句共用 feedback.json，例句优先走中文纠错，其余用 isWord 区分单词词形讲解和词组整体释义。结果按版本、类型、原文、语言、服务和模型保存在当天的 explanations 中。词组使用 study-phrase-v1，单词和例句沿用 study-v2。重新解析跳过缓存读取，成功后更新原键。用 `MARGIN_TEST=study-feedback sh Tests/Integration/run.sh` 验证分流、刷新和失败恢复。可用 `MARGIN_TEST=vocabulary sh Tests/Integration/run.sh` 单独检查日期、行内编辑和讲解复用。短文请求只返回纯文本标题和正文，由 NLTokenizer 分句，StudyLine 用 NLTagger 的英语 lemma 和原词匹配连续词组。覆盖检查、标黄、HTML 与听写共享匹配规则。缺词时先在内存中展示候选稿，采纳后才保存短文、词表快照和风格，重置听写并启动独立的 expressions.json 句式请求。加载历史文件时只校验结构，允许重新打开已采纳的缺词短文。

复习弹窗以按钮下方为首选位置。ReviewEntryView 在固定两行的提示区切换说明和错误信息，避免拼写反馈改变布局。使用 `MARGIN_TEST=review-position sh Tests/Integration/run.sh` 检查弹窗与输入框的位置。ReviewEntryView 使用手动拼写输入，StudyBook.addForReview 校验来源、拼写和重复项后单独读写目标日期，不切换当前表。复制该词条与当前设置匹配的词条解析，按已支持的音色及语速计算文件名并复制已有的词条 WAV，不依赖原表路径。目标表更新 HTML，保留原短文和听写答案。使用 `MARGIN_TEST=review sh Tests/Integration/run.sh` 验证复习添加流程。

词表由 VocabularyTable 承载：NSScrollView 内的单列 NSTableView，每行是缓存的 NSHostingView，内容为 VocabularyRowContent。滚动由 AppKit 平移已有行视图，不再在每一帧运行整窗 SwiftUI 布局、悬停分发和追踪区域更新。行高在表格回调之外用离屏 NSHostingController 按当前宽度测量并缓存，行内编辑等状态改变高度时由行内 onGeometryChange 回报并调用 noteHeightOfRows。离屏测量看不到行内的编辑框等局部状态，所以已有行视图的行以它回报的高度为准，窗口变宽（如进入全屏）后重新测量也不会覆盖，`MARGIN_TEST=vocabulary-edit-resize sh Tests/Integration/run.sh` 验证编辑中的行在窗口变化后保持高度。表格本身不选中行、不接收焦点，禁用状态通过属性传入各行。表头「单词 / 词组」和「例句」之间的把手可拖动调整单词列宽度（120 到 460 点），拖动时只显示预览线，松开后各行按新宽度重新测量，宽度存在 AppStorage 的 vocabularyTermWidth，双击把手恢复默认 182。全屏滚动的卡顿曾由两个条件叠加造成：全屏时窗口顶部安全区不为零，行视图每移动一次就重算安全区并刷新；同时侧栏搜索框若保持输入焦点，每次刷新 SwiftUI 都会重算整窗焦点状态，带动整个窗口重新布局。非全屏时安全区为零，没有东西触发这个循环。现在行的 NSHostingView 设置 safeAreaRegions = []（macOS 13.3 起，13.0 到 13.2 无此加固），表格在 willStartLiveScroll 时让表格外的文本框退出输入状态，两条都不再成立。合成滚动事件走不到 AppKit 的并发滚动路径，测试复现不出这个问题，需要在全屏下用触控板实测。`MARGIN_TEST=vocabulary-perf sh Tests/Integration/run.sh` 打印 54 行列表逐帧滚动的主线程耗时，只作测量不判定通过，MARGIN_PERF_COUNT 可改行数。每行只传入选中状态、本行正在播放的文本和界面语言，并按这些值与词条内容判断相等，流式讲解或播放状态变化时不重绘其他行；VocabularyRow 是单独显示一行时观察模型的外层。讲解结果写入 explanations 时由 StudySheetWriter 在后台串行队列编码写盘，同一表格的连续写入合并为最新一次；同步保存、读取、删除和退出前都先排空队列。VocabularyRow 用互斥手势区分单击解析和双击编辑，单词和例句共用 LookupInput 处理回车保存。单词、词组和例句的 StudyDiscussion 共用 StudyBook 独立的内存对话，例句追问以原句和批改结果为上下文。浮窗和学习卡通过 followUpMarkdown 在显示时排版，保留原始回答作为上下文。追问复用 Ollama 的纯文本追问分支，携带词条、原解析和最近三轮成功问答。取消解析时中止请求并清空对话，追问不进入学习表、HTML 或弹窗缓存。用 `MARGIN_TEST=study-followup sh Tests/Integration/run.sh` 单独验证，其中也覆盖例句追问。VSplitView 在词表和解析区之间提供可拖动分隔线。点击时 VocabularyTable 把文字在行内的位置换算到表格坐标，视口缩小时通过 scrollToVisible 显示该文字。VSplitView 为上方词表保留至少一半高度，拖动和恢复位置都遵守这个限制。用 `MARGIN_TEST=analysis-reveal sh Tests/Integration/run.sh` 检查自动滚动和分隔线位置。DiscussionDivider 覆盖卡片顶部 28 点，按窗口坐标计算鼠标位移，拖动时记录上下比例到 studyDiscussionDividerFraction，重新显示时恢复。用 `MARGIN_TEST=study-panel sh Tests/Integration/run.sh` 检查把手和上沿拖动、跨启动恢复、行末删除入口、旧时限迁移及追问排版。DiscussionScrollAnchor 监听文档高度变化，仅当原视口已在底部时跟随新增内容。用 `MARGIN_TEST=followup-scroll sh Tests/Integration/run.sh` 检查流式回答期间的阅读位置和恢复跟随。

删除日期时，StudyBook 将该日期的 JSON、HTML 和音频目录放入同一临时目录后交给系统废纸篓，失败时尝试移回原处。听写输入框在无选区、无组词且光标位于边界时，通过 DictationKeys 按 blanks 跨词移动或退格。用 `MARGIN_TEST=study-boundaries sh Tests/Integration/run.sh` 验证跨词操作、回车检查和两次启动间的分隔线位置。所有可填项已有输入或在末格回车时执行检查，在错词下显示原文拼写，保留已有答案。听写使用等宽字体逐字显示下划线，按原词补全内部标点，根据当前模式的 blanks 顺序移动焦点。超过词长时同步修正当前编辑器的文字和光标，即使已保存答案没有变化也会生效。使用 `MARGIN_TEST=dictation-length sh Tests/Integration/run.sh` 可单独验证末词长度、退格和替换。可用 `MARGIN_TEST=dictation-dates sh Tests/Integration/run.sh` 单独验证听写输入和日期删除。检查后错词旁的加号调用 StudyBook.addToLatest，写入 dates 中最新的日期。目标是当前表时走 edit 原地更新列表，否则单独读写目标 JSON 与 HTML，不切换当前表。按 StudyLine.key 去重，不复制讲解或音频。可用 `MARGIN_TEST=dictation-add sh Tests/Integration/run.sh` 单独验证。

短文提示词要求自然覆盖全部词条并尽量简洁，并固定首行为 `Title: 标题`、空一行后写正文。Passage.generated 优先识别 Title、标题或加粗标题（含与正文同一行的加粗标题），去掉 Passage 等标签行，旧格式仍按首行启发式判断。写作句式最多 10 个，提示词要求只选雅思写作中常用、可复用的表达并按实用程度排序，不逐句提炼，解析时也截断到前 10 个；用法和译文按讲解简繁设置使用中文。生成后先用 Passage.plainText 去掉成对的 Markdown 强调标记，再分句、匹配词形并确认缺词。旧表加载时在内存中同步清理正文和引用，并按单词顺序调整听写答案索引。可用 `MARGIN_TEST=passage-cleanup sh Tests/Integration/run.sh` 单独验证。朗读全文时 Speech 顺序准备每句 WAV，文件名包含句序和已有语音缓存键。单词、词组和例句首次点击时按需合成，保存到当天音频目录的 vocabulary 子目录。所有学习音频只读写学习目录，缺失时调用 helper，不访问弹窗 SQLite。全文音频全部就绪后，按 Kokoro 固定的 24 kHz 单声道 16 位 PCM 格式拼成一条 WAV，用播放器 currentTime 与各句采样偏移同步高亮。PassageText 在连续的可选择文本中显示句子，听写仍使用单句音频。进入听写、换句或切换模式只更新焦点并停止旧音频，空格或按钮触发播放。PassageSelectionView 根据字形定位句子并在绘制时上移悬停片段。单击经过双击等待期后调用 StudyBook.jump，已有播放器时按句首时间定位，尚未播放或已结束则准备拼接音频并从指定句首开始，保留拖选和双击解析。用 `MARGIN_TEST=passage-controls sh Tests/Integration/run.sh` 验证听写静默、空格、悬停、跳读和选区解析。PassageSelectionView 选中文本后在鼠标旁显示 NSPopover，点击解析才通过独立的 selection 模式请求本机 Ollama 的纯文本结果。忽略首尾标点后用 isWord 区分词义与翻译，弹窗关闭时取消独立请求，不改写单词表讲解。可用 `MARGIN_TEST=selection sh Tests/Integration/run.sh` 测试短文选区解析。两者通过 AVAudioPlayer.rate 实时调整倍速，UserDefaults 的 passageRate 保存共同选择。倍速不参与合成或缓存键计算，句子高亮仍按音源时间同步。StudyWindow 仅在短文和听写播放控件存在时截获无修饰键的空格，保持听写输入焦点。学习窗口、浮窗和设置共用一个语音服务。浮窗打开、关闭和发起讲解时 Reader.reset 只调用 stopPronunciation，停止浮窗自己的发音，不打断短文和听写播放；passage-controls 测试覆盖这一点。

默认集成测试通过模拟 Ollama 检查学习流程。设置 `MARGIN_STUDY_MODEL` 为本机已安装的模型名后执行 `sh Tests/Integration/run.sh` 可对学习请求使用本机默认端口的真实推理，浮窗仍使用模拟服务。

## 原生发音

1. [Speech.swift](Sources/Speech.swift) 首先查询 WAV 缓存。命中直接交给 AVAudioPlayer。
2. 未命中时启动随包的 MarginSpeech 子进程。请求通过 stdin 逐行发送 JSON，包括 UUID、文本、音色和语速。子进程在专用临时目录写 WAV，通过 stdout 返回对应 UUID。一次只执行一个任务。
3. [原生 helper](SpeechHelper/main.swift) 用 eSpeak NG 在本地把文本转换成音素，再用 Kokoro tokenizer 词表生成 token。Swift 从选定音色向量中取对应行，将 token、音色和语速送入 ONNX Runtime 的 CPU 会话，使用原始 Kokoro FP32 权重。金额在生成音素前展开。缓存键包含模型版本、文本、音色和语速。
4. 生成中按 Stop 会终止子进程，播放中按 Stop 停止播放器。播放结束后按设置保留 helper，默认 5 分钟、最短 30 秒。一次性定时器与系统唤醒通知复查截止时间。结果按任务及进程身份匹配，防止过期回调影响下一次播放。

## 构建

[build.sh](build.sh) 针对 arm64、macOS 13 编译原生主程序和语音子进程。产物为项目根目录的 `Margin.app`。默认依赖目录为 `.build/dependencies`，依赖和权重的固定来源及校验值位于 `scripts/`。

[prepare-ollama.sh](scripts/prepare-ollama.sh) 校验 [Ollama v0.40.15](https://github.com/ollama/ollama/releases/tag/v0.40.15) 官方 Darwin 压缩包的 SHA-256，复制 Apple Silicon 所需引擎、MLX 库及第三方声明，逐个签名。内置程序的部署目标为 macOS 14，主程序在 macOS 13 保留外部连接。应用包含 Notices/ollama.txt，语言模型权重另存于应用包外。
