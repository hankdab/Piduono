import SwiftUI

struct AboutSection: View {
  var body: some View {
    Section("关于 Piduono") {
      NavigationLink("隐私政策") { PrivacyNotice() }
      Link("使用帮助", destination: URL(string: "https://github.com/hankdab/Piduono/blob/main/docs/support.md")!)
      NavigationLink("增强识谱 · Basic Pitch") {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            Text("增强识谱在本机使用 Spotify 的 Basic Pitch 模型检测音高和起音。模型保留原许可。")
            Link("Basic Pitch · Spotify", destination: URL(string: "https://github.com/spotify/basic-pitch")!)
            ForEach(["BasicPitch-NOTICE", "BasicPitch-LICENSE"], id: \.self) { name in
              if let file = Bundle.main.url(forResource: name, withExtension: "txt"),
                 let text = try? String(contentsOf: file, encoding: .utf8) {
                Text(verbatim: text).font(.callout).textSelection(.enabled)
              }
            }
          }.padding()
        }.navigationTitle("Basic Pitch")
      }
      NavigationLink("人声分离 · Spleeter") {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            Text("在本机使用 Deezer 的 Spleeter 双轨模型分离歌声。Core ML 模型由 WanChang 项目转换。")
            Link("Spleeter · Deezer", destination: URL(string: "https://github.com/deezer/spleeter")!)
            Link("WanChang", destination: URL(string: "https://github.com/cattenbox/WanChang")!)
            ForEach(["Stems-NOTICE", "Spleeter-LICENSE", "WanChang-LICENSE"], id: \.self) { name in
              if let file = Bundle.main.url(forResource: name, withExtension: "txt"),
                 let text = try? String(contentsOf: file, encoding: .utf8) {
                Text(verbatim: text).font(.callout).textSelection(.enabled)
              }
            }
          }.padding()
        }.navigationTitle("Spleeter")
      }
      NavigationLink("软件许可 · MITNC-1.0") {
        ScrollView {
          if let file = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
             let text = try? String(contentsOf: file, encoding: .utf8) {
            Text(verbatim: text).font(.callout).textSelection(.enabled).padding()
          } else {
            Link("阅读许可全文", destination: URL(string: "https://github.com/hankdab/Piduono/blob/main/LICENSE")!)
          }
        }.navigationTitle("MITNC-1.0")
      }
    }
  }
}

private struct PrivacyNotice: View {
  var body: some View {
    List {
      Section("本机处理") {
        Text("无需账号。Piduono 在本机完成转谱、练习评分和演奏回放，不使用麦克风，不含广告或第三方分析，不跟踪你，也不会自动上传练习数据。")
        Text("应用会临时复制你从「文件」选择的整份音频，用于试听和识别选段。开启人声分离时会额外生成选段的临时人声音轨。释放文件时会尝试删除这些临时文件。导出文件也会临时保存，系统可能清理这些文件。")
      }
      Section("保存与删除") {
        Text("设备会保留曲谱、演奏事件、练习报告、进度和音色等设置。系统计时信息用于计算节拍和演奏间隔。")
        Text("在「曲库」或「我的演奏」里左滑可分别删除记录。删除应用及其数据可移除本机剩余偏好和记录。删除前请先导出要保留的内容。")
      }
      Section("由你决定的分享") {
        Text("导出后，只有你选定的接收方会通过分享面板收到文件。已经分享的副本需要单独管理。系统备份、文件同步和诊断取决于设备及服务设置。")
        Text("以下链接会在 GitHub 打开。反馈可能公开，请勿提交私人音频和个人信息。")
        Link("完整隐私政策", destination: URL(string: "https://github.com/hankdab/Piduono/blob/main/docs/privacy.md")!)
        Link("问题与反馈", destination: URL(string: "https://github.com/hankdab/Piduono/issues")!)
      }
    }.navigationTitle("隐私政策")
  }
}
