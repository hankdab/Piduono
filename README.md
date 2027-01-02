<p align="center"><img src="App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Piduono" width="112"></p>

# Piduono

一款用 SwiftUI 和 AVFoundation 编写的 iPhone、iPad 钢琴应用。上半屏看简谱，下半屏跟着亮键弹。可对调谱面与键盘，也支持横屏自由弹奏。

**第一次试弹**　点左上角的曲名，选《小星星》，再点「听示范」。选「等我弹」后，按亮起的琴键，弹对并松开才会走到下一个音。练熟一句后，可以切到「跟节拍」试试。

[使用帮助 / Support](docs/support.md) · [隐私政策 / Privacy](docs/privacy.md) · [反馈问题](https://github.com/hankdab/Piduono/issues) · [MITNC-1.0](LICENSE)

## 功能

- **分段练习**　选择开始和结束小节，降速或循环练习。用「跟节拍」查看音符、节奏和流畅度报告。部分练习只显示分项结果。
- **音频转谱**　导入 MP3、M4A、WAV 或 AAC，识别整首或拖动波形选段。可选「歌曲 · 有伴奏」或「清唱 · 单音」。有伴奏模式默认打开「增强旋律识别」，用设备上的 Core ML 模型检测同时发声的音，再根据起音、音域和前后乐句选择一条旋律。关闭后可用原有的快速识别。两种方式都不单独提取人声，和声、鼓点及间奏可能造成错漏。内置两段合成练习音频。
- **练习谱**　有伴奏歌曲默认生成入门谱，保留详细谱中所选音的音高、起拍位置和时值，按键至少相隔半拍。选段可按原速听原声、琴声或两者合听。还可选择极简、标准或详细，改音高、时值、节拍或合并碎音。保存简化谱会同时保留详细谱。
- **自由弹奏**　支持多点触控、切换音区、延音和六种音色，包括三角钢琴和八音盒。
- **回听与导出**　回放演奏、截取片段或换音色，可导出 M4A、WAV 或 MIDI。录制的是琴键与踏板事件，无需麦克风。

## 编译运行

1. 在 macOS 上用 Xcode 27.2 打开 `Piduono.xcodeproj`，选中 `Piduono` 方案。最低部署目标为 iOS 或 iPadOS 17.0。折叠状态监听需要包含相应接口的 SDK 和支持该功能的设备。
2. 选择 iPhone 或 iPad 模拟器，按 ⌘R 运行。真机运行时，在 Signing & Capabilities 里选择自己的开发团队和唯一的 Bundle Identifier。
3. 工程已附在仓库中，没有第三方包依赖。要重新生成工程，在仓库根目录执行 `xcodegen generate`。如有配置改动，请同时更新 `project.yml`。

## 离线测试

在仓库根目录运行 `bash Tests/run.sh`。测试包括计分与节奏、演奏事件、音色与文件导出、单音识别、长曲谱、简化与校对。脚本会编译内置 Core ML 模型。在 Mac 上装有 FFmpeg 时还会对内置合成混音的音高、起音和入门谱做回归测试。环境缺少 AAC 编码器时，M4A 检查会显示 SKIP，可在支持 AAC 的设备上复验。

Debug 构建可添加启动参数 `-DuoProbe` 来执行应用内离线自检，使用临时演奏与内置音阶。请勿在公开 Issue 中上传私人录音、签名文件或账号资料。

在 Mac 上用浏览器打开 [入门谱试听](Tests/入门谱试听.html)，可以从本机选择同一首歌的原曲和两版等长钢琴示范，试听时随时切换音轨。两版都应包含初始休止，按原速导出。页面只在本地读取文件，未配置试听素材时显示文件选择器。

## Third-party model

[Spotify Basic Pitch](https://github.com/spotify/basic-pitch/tree/fa5997af0a8210982619003269994a1be25eddf3/basic_pitch/saved_models/icassp_2022/nmp.mlpackage) 的原始 Core ML 模型保存在 `App/ThirdParty/NMP.mlpackage`，沿用 [Apache-2.0](App/ThirdParty/BasicPitch-LICENSE.txt) 和[原作者声明](App/ThirdParty/BasicPitch-NOTICE.txt)。可在应用内「关于 Piduono」查看。其许可独立于下方的 Piduono 许可。

## License

Copyright © 2027 hankdab. This project uses the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE) with the identifier `LicenseRef-MITNC-1.0`. Review the exclusion and redistribution conditions in the license before reuse.
