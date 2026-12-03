# Potato

A native macOS video player with local English speech recognition and English–Chinese subtitles translated by your chosen AI provider.

Potato 是一款面向沉浸播放的 macOS 原生本地视频播放器，在本机识别英文语音，并用你选择的 AI 供应商生成中英双语字幕。

![沉浸双语播放](docs/assets/feature-player.png)

## 功能

- **播放器**　单击资料库里的视频即在同一窗口播放。窗口按视频比例调整，可按住画面移动。全屏时自动隐藏菜单栏与 Dock；播放中鼠标静止 2.5 秒后自动隐藏标题、控制条与鼠标指针，移动鼠标即恢复。控制条可单独拖动，倍速、字幕模式与按需翻译在齿轮菜单里调整。
- **资料库**　默认使用列表视图，每个视频占一行，可用工具栏切换为网格。支持导入或拖入 `.mp4`、`.mov`、`.m4v`，随视频导入同目录下的同名外挂字幕。原文可用 `.srt` 或 `.en.srt`，已有原文时也可一并导入 `.zh.srt` 译文。
- **本地识别**　使用 FluidAudio 和 NVIDIA Parakeet TDT 0.6B v2 识别英文语音。首次使用需下载约 450 MB 的模型，之后可离线识别。

![资料库与本地离线识别](docs/assets/feature-library-asr.png)

- **翻译**　支持 OpenAI、Anthropic、Google Gemini、DeepSeek、OpenRouter 和自定义 OpenAI 兼容服务（在「设置 → AI 供应商」配置）。采用**按播放进度按需翻译**：有标点源直通整句单次模型翻译，长句在句内按自然停顿同步拆分中英双语屏并向静音微延，跳播时即时取消旧窗口在途请求并持久化缓存复用。可在「设置 → 翻译」或播放设置菜单切换**播放时自动开始 / 手动开始**，并编辑全局术语表。可选开启**增强翻译上下文**（默认关闭）：先对全片做一次主题与人名术语分析，并为每段附上前后原文，提升译名与指代一致性，输入用量约增加四成。

![多 AI 供应商与按需翻译](docs/assets/feature-translation.png)

- **字幕**　可切换双语、仅原文、仅译文或关闭。自动折行时优先在标点或自然词边界断开（不劈词、不截断）。在「设置 → 字幕样式」可分别选择两种语言的本机字体、字形、字号和自定义颜色，并实时预览背景、顺序和底距。
- **外观**　资料库、设置和播放窗口统一使用浅色、深色或跟随系统。

![字幕样式定制与深浅双主题](docs/assets/feature-style-theme.png)

## 快捷键

| 快捷键 | 操作 |
| --- | --- |
| `Space` / `K` | 播放或暂停 |
| `←` / `→` | 后退 / 前进 5 秒 |
| `J` / `L` | 后退 / 前进 10 秒 |
| `⇧←` / `⇧→` | 后退 / 前进 30 秒 |
| `↑` / `↓` | 提高 / 降低音量 5 个百分点 |
| `M` | 静音或恢复音量 |
| `[` / `]` | 降低 / 提高一档倍速 |
| `\` | 恢复 1× 倍速 |
| `⌘[` / `⌘]` | 跳到上一句 / 下一句字幕 |
| `C` | 循环切换字幕显示模式，跳过不可用的模式 |
| `S` | 打开或关闭播放设置 |
| `F` / `⌃⌘F` | 切换全屏 |
| `Esc` | 退出全屏或关闭播放设置 |
| `⌘O` | 导入视频 |
| `⌘,` | 打开主窗口侧栏中的设置 |
| `⌘W` | 关闭窗口 |

## 系统要求

- macOS 15 或更新版本
- 搭载 Apple Silicon 的 Mac
- macOS 26 或更新版本使用原生 Liquid Glass 控制条

## 从源码构建

安装 Xcode 和 Homebrew 后，在项目根目录执行以下命令。XcodeGen 根据 `project.yml` 生成 `Potato.xcodeproj`。

```sh
brew install xcodegen
xcodegen
xcodebuild -project Potato.xcodeproj -scheme Potato -configuration Release -derivedDataPath build build
```

运行单元测试：

```sh
xcodebuild test -project Potato.xcodeproj -scheme Potato -derivedDataPath build -destination 'platform=macOS'
```

产物位于 `build/Build/Products/Release/Potato.app`。生成工程后，也可用 `open Potato.xcodeproj` 在 Xcode 中打开并构建。

本地构建使用临时签名（ad-hoc）。如果首次打开时被 macOS 拦截，确认应用来自你信任的构建后，前往「系统设置 → 隐私与安全性」，点击该应用对应的「仍要打开」并确认。

## 数据位置

- 资料库默认位于 `~/Movies/Potato`，可在「设置 → 通用」修改。按需翻译增量缓存保存在各影片目录的 `translation-cache.json`，全片看完后自动合并为 `source.en.srt` / `source.zh.srt` 并清理。开启增强翻译时，全片分析结果保存在同目录 `translation-brief.json`。
- 模型和全局术语表位于 `~/Library/Application Support/Potato` 下的 `Models/` 和 `terminology.txt`。
- API Key 保存在 macOS 钥匙串。

## 隐私

视频和音频始终留在本机。Potato 将字幕文本发送给你选择的 AI 供应商进行翻译（无标点源会先恢复断句）。翻译请求也会附带视频标题，以及可用的上下文文本和命中的术语条目。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| `Sources/App/` | 应用入口、窗口和菜单注册 |
| `Sources/ASR/` | 识别模型管理和本地语音识别 |
| `Sources/Library/` | 资料库界面和视频卡片 |
| `Sources/Models/` | 视频导入、资料库数据和 SRT 解析 |
| `Sources/Pipeline/` | 本地语音识别队列与进度状态界面 |
| `Sources/Player/` | 视频播放、全屏控制、语义换行与按需翻译调度 |
| `Sources/Settings/` | 应用设置和 AI 供应商配置界面 |
| `Sources/Support/` | 偏好设置、钥匙串、字幕样式和主题 |
| `Sources/Translation/` | 确定性分批、整句单次翻译、句内中英分屏、增量缓存与供应商客户端 |
| `Tests/` | 按需调度、句内分屏、缓存复用与语义换行单元测试 |

## 致谢

- 本地语音识别框架 [FluidAudio](https://github.com/FluidInference/FluidAudio)
- 英文语音识别模型 [NVIDIA Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2)

## 许可证

MIT，见 [LICENSE](LICENSE)。
