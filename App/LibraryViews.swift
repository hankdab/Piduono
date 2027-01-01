import SwiftUI

struct SongList: View {
  @ObservedObject var s: Studio
  var body: some View {
    List {
      Section {
        Button {
          s.sheet = .importFile
        } label: {
          Label("从音频扒谱", systemImage: "waveform.badge.plus")
        }
        Button {
          s.setMode(.free)
          s.sheet = nil
        } label: {
          Label("自由弹奏", systemImage: "pianokeys")
        }
      }
      songs("内置练习", Song.library)
      if !s.imports.isEmpty { songs("我的曲谱", s.imports) }
    }.navigationTitle("曲库")
  }
  func songs(_ name: String, _ items: [Song]) -> some View {
    Section(name) {
      ForEach(items) { song in
        Button {
          s.choose(song)
          s.sheet = nil
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 5) {
              Text(song.title).font(.headline).foregroundStyle(.white)
              Text("\(song.label)  ·  \(Int(song.bpm)) BPM  ·  \(song.bars) 小节").font(.subheadline)
                .foregroundStyle(Color.fog)
            }
            Spacer()
            if s.song.id == song.id { Image(systemName: "checkmark.circle.fill") }
          }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
          if s.imports.contains(where: { $0.id == song.id }) && !song.isEasy {
            Button("生成入门谱") { s.practiceEasy(song) }.tint(.teal)
          }
        }
        .swipeActions {
          if s.imports.contains(where: { $0.id == song.id }) {
            Button(role: .destructive) {
              s.imports.removeAll { $0.id == song.id }
              s.save(s.imports, "songs.json")
            } label: {
              Text("删除")
            }
          }
        }
      }
    }
  }
}
struct PracticeSettings: View {
  @ObservedObject var s: Studio
  var body: some View {
    Form {
      Section("演奏") {
        Picker("模式", selection: Binding(get: { s.mode }, set: { s.setMode($0) })) {
          ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
        }
        Toggle("节拍器", isOn: $s.click)
        Toggle("轻触反馈", isOn: $s.useHaptic).onChange(of: s.useHaptic) { _, v in
          UserDefaults.standard.set(v, forKey: "haptic")
        }
        if s.bluetooth { Text("无线输出存在延迟，建议改用扬声器或有线耳机进行跟拍。").foregroundStyle(Color.honey) }
      }
      if s.mode != .free {
        if s.imports.contains(where: { $0.id == s.song.id }) && !s.song.isEasy {
          Section {
            Button {
              s.practiceEasy(s.song)
            } label: {
              Label("把当前曲谱简化为入门谱", systemImage: "music.note")
            }
          } footer: {
            Text("保留原来的音区和起拍位置，过密处至少间隔半拍。原谱保留在曲库。")
          }
        }
        Section("练习范围") {
          Toggle("循环练习，每遍单独保存", isOn: $s.looping).onChange(of: s.looping) { _, _ in s.cycle = 1 }
          Stepper(
            "从第 \(s.beginBar+1) 小节开始",
            value: Binding(get: { s.beginBar }, set: { s.range($0, s.lastBar) }), in: 0...s.lastBar)
          Stepper(
            "到第 \(s.lastBar+1) 小节结束",
            value: Binding(get: { s.lastBar }, set: { s.range(s.beginBar, $0) }),
            in: s.beginBar...(s.song.bars - 1))
          Button("恢复全曲") { s.range(0, s.song.bars - 1) }
          if s.song.tonic != 0 {
            Button("另存白键优先版") {
              let item = s.song.whiteVersion()
              s.add(item)
              s.choose(item)
              s.sheet = nil
            }
            Text("整体移调到 1 = C，保留临时升降音。").font(.caption)
          }
        }
      }
      Section("屏幕") {
        Toggle("对调谱面与键盘", isOn: $s.swapped)
        if s.mode != .beat {
          Picker("白键数量", selection: $s.width) {
            ForEach(s.mode == .free ? [8, 10, 15] : [8, 10], id: \.self) { v in Text("\(v)").tag(v)
            }
          }.pickerStyle(.segmented).onChange(of: s.width) { _, _ in s.showKey() }
        }
        Text("把内屏摄像头一侧立起。横握摊平时可用自由弹奏和 15 个白键。").font(.footnote).foregroundStyle(Color.fog)
      }
      AboutSection()
    }.navigationTitle("练习设置")
  }
}
struct ToneList: View {
  @ObservedObject var s: Studio
  var body: some View {
    List {
      Section("轻点音色试听并选用") {
        ForEach(Tone.allCases) { t in
          Button {
            s.setTone(t)
            s.sample(64, t)
          } label: {
            HStack {
              Image(systemName: "waveform")
              Text(t.title).foregroundStyle(.white)
              Spacer()
              if s.tone == t { Image(systemName: "checkmark") }
            }.padding(.vertical, 8)
          }
        }
      }
    }.navigationTitle("选择音色")
  }
}

struct ReportView: View {
  @ObservedObject var s: Studio
  var body: some View {
    ScrollView {
      if let r = s.report {
        VStack(alignment: .leading, spacing: 23) {
          Text(s.mode == .free ? "自由弹奏" : s.song.title).font(.title.bold())
          if let score = r.score {
            HStack(alignment: .firstTextBaseline) {
              Text("\(score)").font(.system(size: 74, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.jade)
              Text("分")
            }
          }
          let titles = s.mode == .wait ? ["首次按对率", "按键次数", "停顿次数"] : ["音符正确率", "节奏准确率", "流畅度"]
          ForEach(r.values.indices, id: \.self) { i in
            HStack {
              Text(titles[i])
              Spacer()
              Text(r.values[i]).monospacedDigit().foregroundStyle(Color.jade)
            }
            Divider()
          }
          Text(r.message).foregroundStyle(Color.fog).lineSpacing(6)
          if let k = r.retry {
            Button("慢练第 \(max(1,k)) 至 \(k+1) 小节") {
              s.setMode(.wait)
              s.range(max(k - 1, 0), k)
              s.speed = 0.75
              s.sheet = nil
            }.buttonStyle(.bordered)
          }
          if s.currentTake != nil {
            Button {
              s.sheet = .takes
            } label: {
              Label("回听与导出", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).foregroundStyle(Color.sea).controlSize(.large)
          }
          Button("再弹一遍") {
            s.reset()
            s.sheet = nil
          }.frame(maxWidth: .infinity)
        }.padding(24)
      }
    }.navigationTitle(s.report?.title ?? "练习报告")
  }
}
struct Recordings: View {
  @ObservedObject var s: Studio
  var body: some View {
    List {
      if s.takes.isEmpty {
        ContentUnavailableView(
          "还没有演奏记录", systemImage: "waveform", description: Text("跟练一段旋律，或在自由弹奏中点录制。"))
      }
      ForEach(s.takes) { take in
        NavigationLink {
          TakeDetail(s: s, take: take)
        } label: {
          VStack(alignment: .leading, spacing: 6) {
            Text(take.title).font(.headline)
            HStack {
              Text(take.created.formatted(date: .abbreviated, time: .shortened))
              Text(clock(take.span))
              if let score = take.report?.score { Text("\(score) 分").foregroundStyle(Color.jade) }
            }.font(.caption).foregroundStyle(Color.fog)
          }
        }
      }.onDelete { indexes in
        s.takes.remove(atOffsets: indexes)
        s.save(s.takes, "takes.json")
      }
    }.navigationTitle("我的演奏")
  }
}
private struct TakeDetail: View {
  @ObservedObject var s: Studio
  let take: Take
  @UIState var tone: Tone?
  @UIState var start = 0.0
  @UIState var end = 0.0
  @UIState var ready: URL?
  @UIState var format = "m4a"
  @UIState var busy = false
  @UIState var error: String?
  @UIState var title = ""
  var selection: [PlayEvent] { take.clipped(start, end, tone: tone) }
  var body: some View {
    Form {
      Section("演奏") {
        TextField("命名", text: $title)
        Picker("音色", selection: $tone) {
          Text("演奏时的音色").tag(nil as Tone?)
          ForEach(Tone.allCases) { t in Text(t.title).tag(Optional(t)) }
        }
        if let r = take.report { Text(r.message).font(.footnote).foregroundStyle(Color.fog) }
        Button("另存为新版本") {
          var copy = take
          copy.id = UUID()
          copy.title = title + " · " + (tone?.title ?? "副本")
          copy.events = selection
          copy.created = Date()
          if start > 0 || end < take.span { copy.report = nil }
          s.takes.insert(copy, at: 0)
          s.save(s.takes, "takes.json")
          error = "新版本已保存在「我的演奏」。"
        }.disabled(!selection.contains { $0.key >= 0 && $0.down })
      }
      Section("选择片段  ·  " + clock(start) + " – " + clock(end)) {
        Slider(value: $start, in: 0...max(0.01, end - 0.05))
        Slider(value: $end, in: min(start + 0.05, take.span - 0.01)...take.span)
        ProgressView(value: min(1, s.previewTime / max(0.05, end - start)))
        Button(s.previewing ? "停止回听" : "试听片段") {
          if s.previewing { s.stopReplay() } else { s.replay(selection) }
        }
      }
      Section("导出到文件或分享") {
        Picker("格式", selection: $format) {
          ForEach(["m4a", "wav", "mid"], id: \.self) { f in
            Text(f == "mid" ? "MIDI" : f.uppercased()).tag(f)
          }
        }.pickerStyle(.segmented)
        Text(format == "mid" ? "保留按键和踏板事件。其他软件的音色可能不同。" : "只保留实际演奏的琴声，不含原曲和节拍器。").font(.footnote)
        if busy {
          ProgressView("正在导出…")
        } else if let file = ready {
          ShareLink(item: file) {
            Label("存储或分享 " + file.lastPathComponent, systemImage: "square.and.arrow.up")
          }
        } else {
          Button("生成文件") { export() }
        }
        if let error { Text(error).font(.footnote).foregroundStyle(Color.honey) }
      }
    }
    .navigationTitle("回放与导出").scrollContentBackground(.hidden).background(Color.sea)
    .disabled(busy)
    .onAppear {
      title = take.title
      end = take.span
    }
    .onDisappear { s.stopReplay() }
    .onChange(of: format) { _, _ in invalidate() }
    .onChange(of: title) { _, _ in invalidate() }
    .onChange(of: tone) { _, _ in invalidate() }
    .onChange(of: start) { _, _ in invalidate() }
    .onChange(of: end) { _, _ in invalidate() }
  }
  func invalidate() {
    s.stopReplay()
    ready = nil
    error = nil
  }
  func export() {
    invalidate()
    let notes = selection
    let ext = format
    guard notes.contains(where: { $0.key >= 0 && $0.down }) else {
      error = "请选一段有演奏的片段。"
      return
    }
    let name = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(
      separator: "-")
    let path = URL.temporaryDirectory.appendingPathComponent(
      String(name.prefix(40)) + "-" + String(UUID().uuidString.prefix(5))
    ).appendingPathExtension(ext)
    busy = true
    Task {
      defer { busy = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try PianoAudio.export(notes, format: ext, to: path)
        }.value
        ready = path
      } catch { self.error = error.localizedDescription }
    }
  }
}
