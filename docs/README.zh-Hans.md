# 屏幕反馈 · macOS

[English](../README.md) · [观看 55 秒演示](demo.mp4) · [查看双语字幕](demo.zh-en.srt)

在软件里边操作边说出修改意见。要指出具体位置时，直接在屏幕上画线、圈选，按一个键就能存图、清除笔迹、继续操作。报告会把截图和时间相近的口述放在一起，未画线时说的话也会保留在完整转写中。

演示使用较早版本的实录，个人标识已遮挡。部分菜单文字和粘贴内容按公开版做了后期调整，视频为静音。

## 安装

需要 macOS 15 或更新版本、Xcode 16 或对应的命令行工具、Python 3.9 或更新版本。以下命令使用 [Homebrew](https://brew.sh/zh-cn/) 安装语音处理工具。

```sh
git clone https://github.com/sds33233/screen-feedback-mac.git
cd screen-feedback-mac
brew install python ffmpeg whisper.cpp
./scripts/setup-model.sh
./build.sh
open "dist/Screen Feedback.app"
```

在 Intel Mac 上，Homebrew 可能需要从源码编译 [FFmpeg](https://formulae.brew.sh/formula/ffmpeg) 和 [whisper.cpp](https://formulae.brew.sh/formula/whisper.cpp)。如果已经装好工具，可以跳过 Homebrew 那一步。应用会检查 `/usr/local/bin` 和 `/opt/homebrew/bin`。安装在其他位置时，可在 `~/Library/Application Support/ScreenFeedbackMac/runtime-config.json` 中用 `ffmpeg` 和 `whisperBinary` 指定两个可执行文件的绝对路径。只需录制和截图报告时，保留 Python 即可，可跳过 Homebrew 和下载模型两步。

模型安装脚本会下载约 148 MB 的多语言模型并核对校验值。缺少语音组件时，软件会提示，仍能录制和生成截图报告。生成报告需要 Python。应用在本地签名，建议先放到最终位置再授权，重新构建后 macOS 可能要求重新授权。

## 用一次就能上手

1. 点菜单栏的「反馈」，选择主屏、副屏或已接入的扩展屏。按提示允许屏幕录制和麦克风访问。
2. 点「开始录制」或按 **⌃⌥F**。正常使用软件，同时描述想修改的内容。
3. 再按 **⌃⌥F** 并松开所有键，按住鼠标左键拖动画线。默认按 **Esc** 保存截图、清空线条并退出画线。两个快捷键均可修改，视频中使用了自定义的空格键。
4. 中途可以暂停和继续。点「完成并复制」，等待本地整理完成，再用「查看截图和文字」核对内容。
5. 点 **「复制并返回」** 回到刚才使用的应用，按 **⌘V** 粘贴，检查后自行发送。也可点「仅复制内容」。软件不会替你选择聊天或发送信息。

复制的是提示词和本地报告路径。能访问该文件夹的助手可以按路径读取。网页聊天或远程助手无法访问时，请把核对过的 Markdown 报告和相关截图作为附件上传。

## 语言与文件

「语言」默认跟随系统，可切换 11 种界面选项。界面、新报告、HTML 预览及复制提示词会使用所选语言。现有报告不会重写。「口述语言」默认自动识别，也能单独选择，转写保留原语言。时间相近的口述不一定在描述同一处标记，请核对原始录制。

公开版默认保存到 `~/Movies/Screen Feedback`。可改为本地或外接盘目录，原有记录不会迁移。已选外盘断开后不会改存到其他磁盘。软件不会上传录屏。分享前请检查窗口、通知、用户名、路径和声音。清理录制会将你勾选并确认的记录整组移入废纸篓。

[测试范围](TESTING.md) · [MIT 许可证](../LICENSE) · [第三方组件与致谢](../THIRD_PARTY_NOTICES.md)
