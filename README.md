<p align="center"><img src="App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Piduono" width="112"></p>

# Piduono

一款用 SwiftUI 和 AVFoundation 编写的 iPhone、iPad 钢琴应用。上半屏看简谱，下半屏跟着亮键弹。可对调谱面与键盘，也支持横屏自由弹奏。

**第一次试弹**　点左上角的曲名，选《小星星》，再点「听示范」。选「等我弹」后，按亮起的琴键，弹对并松开才会走到下一个音。练熟一句后，可以切到「跟节拍」试试。

[使用帮助 / Support](docs/support.md) · [隐私政策 / Privacy](docs/privacy.md) · [反馈问题](https://github.com/hankdab/Piduono/issues) · [MITNC-1.0](LICENSE)

## 功能

- **分段练习**　选择开始和结束小节，降速或循环练习。用「跟节拍」查看音符、节奏和流畅度报告。部分练习只显示分项结果。
- **单音转谱**　导入 MP3、M4A、WAV 或 AAC，选取一段单音旋律，在设备上识别、试听和校对。内置合成音阶可供试用。和弦、多声部及复杂伴奏会干扰识别。
- **自由弹奏**　支持多点触控、切换音区、延音和六种音色，包括三角钢琴和八音盒。
- **回听与导出**　回放演奏、截取片段或换音色，可导出 M4A、WAV 或 MIDI。录制的是琴键与踏板事件，无需麦克风。

## 编译运行

1. 在 macOS 上用 Xcode 27.2 打开 `Piduono.xcodeproj`，选中 `Piduono` 方案。最低部署目标为 iOS 或 iPadOS 17.0。折叠状态监听需要包含相应接口的 SDK 和支持该功能的设备。
2. 选择 iPhone 或 iPad 模拟器，按 ⌘R 运行。真机运行时，在 Signing & Capabilities 里选择自己的开发团队和唯一的 Bundle Identifier。
3. 工程已附在仓库中，没有第三方包依赖。要重新生成工程，在仓库根目录执行 `xcodegen generate`。如有配置改动，请同时更新 `project.yml`。

## 离线测试

在仓库根目录运行 `bash Tests/run.sh`。测试包括计分与节奏、演奏事件、音色与文件导出、单音识别。环境缺少 AAC 编码器时，M4A 检查会显示 SKIP，可在支持 AAC 的设备上复验。

Debug 构建可添加启动参数 `-DuoProbe` 来执行应用内离线自检，使用临时演奏与内置音阶。请勿在公开 Issue 中上传私人录音、签名文件或账号资料。

## License

Copyright © 2027 hankdab. This project uses the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE) with the identifier `LicenseRef-MITNC-1.0`. Review the exclusion and redistribution conditions in the license before reuse.
