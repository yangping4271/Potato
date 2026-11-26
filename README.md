# Potato

A native macOS video player with local English speech recognition and English–Chinese subtitles translated by your chosen AI provider.

Potato 是一款面向沉浸播放的 macOS 原生本地视频播放器，在本机识别英文语音，并用你选择的 AI 供应商生成中英双语字幕。

## 功能

- **资料库**　导入或拖入 `.mp4`、`.mov`、`.m4v`，随视频导入同目录下的同名外挂字幕。原文可用 `.srt` 或 `.en.srt`，已有原文时也可一并导入 `.zh.srt` 译文。
- **播放器**　支持原生全屏，播放时控制栏自动隐藏。单击画面播放或暂停，双击切换全屏。文稿面板可搜索字幕并点击跳转，支持 0.5× 至 2× 倍速及音量调节。
- **字幕**　可切换双语、仅原文、仅译文或关闭，调整字号、双语顺序和背景样式（无底、描边、半透明底）。
- **本地识别**　使用 FluidAudio 和 NVIDIA Parakeet TDT 0.6B v2 识别英文语音。首次使用需下载约 450 MB 的模型，之后可离线识别。
- **翻译**　支持 OpenAI、Anthropic、Google Gemini、DeepSeek、OpenRouter 和自定义 OpenAI 兼容服务。在「设置 → AI 供应商」配置并选择服务后，可将英文字幕翻译为简体中文。字幕以文本形式发送。
- **外观**　资料库和设置支持浅色、深色或跟随系统，播放窗口采用深色外观。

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
| `S` | 打开或关闭字幕菜单 |
| `T` | 显示或隐藏文稿面板 |
| `F` / `⌃⌘F` | 切换全屏 |
| `Esc` | 退出全屏或关闭字幕菜单 |
| `⌘O` | 导入视频 |
| `⌘,` | 打开设置 |
| `⌘W` | 关闭窗口 |

## 系统要求

- macOS 15 或更新版本
- 搭载 Apple Silicon 的 Mac

## 从源码构建

安装 Xcode 和 Homebrew 后，在项目根目录执行以下命令。XcodeGen 根据 `project.yml` 生成 `Potato.xcodeproj`。

```sh
brew install xcodegen
xcodegen
xcodebuild -project Potato.xcodeproj -scheme Potato -configuration Release -derivedDataPath build build
```

产物位于 `build/Build/Products/Release/Potato.app`。生成工程后，也可用 `open Potato.xcodeproj` 在 Xcode 中打开并构建。

本地构建使用临时签名（ad-hoc）。如果首次打开时被 macOS 拦截，确认应用来自你信任的构建后，前往「系统设置 → 隐私与安全性」，点击该应用对应的「仍要打开」并确认。

## 数据位置

- 资料库默认位于 `~/Movies/Potato`，可在「设置 → 通用」修改。
- 模型和全局术语表位于 `~/Library/Application Support/Potato` 下的 `Models/` 和 `terminology.txt`。
- API Key 保存在 macOS 钥匙串。

## 隐私

视频和音频始终留在本机。Potato 将字幕文本发送给你选择的 AI 供应商进行断句和翻译。翻译请求也会附带视频标题，以及可用的上下文文本和命中的术语条目。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| `Sources/App/` | 应用入口、窗口和菜单注册 |
| `Sources/ASR/` | 识别模型管理和本地语音识别 |
| `Sources/Library/` | 资料库界面和视频卡片 |
| `Sources/Models/` | 视频导入、资料库数据和 SRT 解析 |
| `Sources/Pipeline/` | 字幕任务队列和进度界面 |
| `Sources/Player/` | 视频播放、控制栏、字幕和文稿面板 |
| `Sources/Settings/` | 应用设置和 AI 供应商配置界面 |
| `Sources/Support/` | 偏好设置、钥匙串、字幕样式和主题 |
| `Sources/Translation/` | 字幕断句、时间戳对齐、翻译和供应商 API 客户端 |

## 致谢

- 本地语音识别框架 [FluidAudio](https://github.com/FluidInference/FluidAudio)
- 英文语音识别模型 [NVIDIA Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2)

## 许可证

MIT，见 [LICENSE](LICENSE)。
