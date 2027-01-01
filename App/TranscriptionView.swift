import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A private copy survives exactly as long as the player or background decoder needs it.
private final class ImportedClip: @unchecked Sendable {
  let url: URL
  let title: String
  init(_ source: URL) throws {
    let granted = source.startAccessingSecurityScopedResource()
    defer { if granted { source.stopAccessingSecurityScopedResource() } }
    let ext = source.pathExtension.lowercased()
    guard ["mp3", "m4a", "wav", "aac"].contains(ext),
      try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else {
      throw Transcriber.Problem.noAudio
    }
    title = source.deletingPathExtension().lastPathComponent
    url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(ext)
    do {
      try FileManager.default.copyItem(at: source, to: url)
      guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
        throw Transcriber.Problem.noAudio
      }
    } catch {
      try? FileManager.default.removeItem(at: url)
      throw error
    }
  }
  deinit { try? FileManager.default.removeItem(at: url) }
}

private typealias ImportState<Value> = SwiftUI.State<Value>

@MainActor
struct TranscriptionView: View {
  @ObservedObject var s: Studio
  @Environment(\.scenePhase) private var scenePhase
  @ImportState private var picking = false
  @ImportState private var clip: ImportedClip?
  @ImportState private var player: AVAudioPlayer?
  @ImportState private var duration = 0.0
  @ImportState private var start = 0.0
  @ImportState private var end = 0.0
  @ImportState private var busy = false
  @ImportState private var errorText = ""
  @ImportState private var job: Task<Void, Never>?
  @ImportState private var playerStop: Task<Void, Never>?
  @ImportState private var playing = false
  @ImportState private var title = ""
  @ImportState private var tonic = 0
  @ImportState private var bpm = 100.0
  @ImportState private var notes: [HeardNote] = []
  @ImportState private var method = ""
  @ImportState private var selected = 0
  @ImportState private var proposal: Int?
  @ImportState private var simplified = false
  @ImportState private var white = false
  @ImportState private var reviewed = Set<Int>()
  @ImportState private var downbeat = 0
  @ImportState private var originals: [HeardNote] = []
  private var uncertain: [Int] {
    notes.indices.filter { !reviewed.contains($0) && notes[$0].confidence < 0.7 }
  }

  var body: some View {
    Form {
      Section {
        Button {
          picking = true
        } label: {
          Label(clip == nil ? "从「文件」选择音频" : "更换音频", systemImage: "doc.badge.plus")
        }
        .disabled(busy)
        if let demo = Bundle.main.url(forResource: "duoprobe", withExtension: "mp3") {
          Button {
            load(demo, example: true)
          } label: {
            Label("试用内置音频 · 上下行音阶", systemImage: "music.note")
          }.disabled(busy)
        }
        if let clip {
          Text(clip.title == "duoprobe" ? "示例音频 · 合成音阶 MP3" : clip.title).lineLimit(2)
          selectionControls
        }
      } header: {
        Text("导入歌曲")
      } footer: {
        Text("支持可读取的 MP3、M4A、WAV、AAC。仅在本机检测单音旋律，建议选 8 至 16 小节独唱或哼唱。复杂伴奏可能干扰识别。")
      }
      if busy {
        HStack {
          ProgressView()
          Text("正在读取音频…")
          Spacer()
          Button("取消") { cancel() }
        }
      }
      if !errorText.isEmpty { Text(errorText).foregroundStyle(Color.honey) }
      if !notes.isEmpty {
        review
        settings
      }
    }
    .navigationTitle("导入与校对")
    .tint(.jade)
    .fileImporter(
      isPresented: $picking,
      allowedContentTypes: [.mp3, .mpeg4Audio, .wav, UTType(filenameExtension: "aac") ?? .audio]
    ) { result in
      switch result {
      case .success(let url): load(url)
      case .failure(let e):
        if (e as NSError).code != NSUserCancelledError { errorText = "未能打开音频，请确认文件已下载到本机。" }
      }
    }
    .onChange(of: scenePhase) { _, phase in if phase != .active { stop() } }
    .onDisappear {
      cancel()
      player = nil
      clip = nil
    }
  }

  @ViewBuilder private var selectionControls: some View {
    Group {
      LabeledContent("选段起点", value: clipClock(start))
      Slider(
        value: Binding(
          get: { start },
          set: { v in
            let span = end - start
            updateRange(v, min(duration, v + span))
          }), in: 0...max(0.001, duration - 0.1)
      )
      .accessibilityLabel("选段起点")
      LabeledContent(
        "选段终点", value: clipClock(end) + "  ·  " + String(format: "%.1f 秒", end - start))
      Slider(
        value: Binding(get: { end }, set: { updateRange(start, $0) }),
        in: min(start + 0.05, duration - 0.001)...duration
      )
      .accessibilityLabel("选段终点")
      HStack {
        Button(playing ? "停止试听" : "试听选段") { listen(start, end) }
        Spacer()
        Button("前 24 秒") { updateRange(0, min(24, duration)) }
      }.buttonStyle(.borderless)
      Button {
        analyze()
      } label: {
        Label("识别这段旋律", systemImage: "waveform")
          .frame(maxWidth: .infinity, minHeight: 36)
      }
      .buttonStyle(.borderedProminent).foregroundStyle(Color.sea)
      .disabled(end - start < 0.1)
    }.disabled(busy)
  }

  @ViewBuilder private var review: some View {
    Section {
      Text(method).font(.footnote).foregroundStyle(Color.fog)
      HStack {
        Text("共 \(notes.count) 个音")
        Spacer()
        Button(uncertain.isEmpty ? "已检查存疑音" : "下一个存疑音 · \(uncertain.count)") {
          if let next = uncertain.first(where: { $0 > selected }) ?? uncertain.first {
            select(next)
          }
        }.disabled(uncertain.isEmpty)
      }
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(spacing: 7) {
            ForEach(notes.indices, id: \.self) { index in
              Button {
                select(index)
              } label: {
                noteCell(index)
              }
              .buttonStyle(.plain).id(index)
            }
          }.padding(.vertical, 4)
        }
        .onChange(of: selected) { _, i in proxy.scrollTo(i, anchor: .center) }
        .onAppear { proxy.scrollTo(selected, anchor: .center) }
      }
      if notes.indices.contains(selected) {
        candidates(notes[selected])
        advanced(notes[selected])
      }
    } header: {
      Text("原调听选 · 虚线标记存疑音")
    } footer: {
      Text("点选一个音，听原声和相邻的候选音，再确认或保留。未校对的存疑音会影响整曲评分。")
    }
  }

  private func noteCell(_ i: Int) -> some View {
    let n = notes[i]
    let flagged = n.confidence < 0.7 && !reviewed.contains(i)
    return VStack(spacing: 5) {
      Text("\(i + 1)").font(.caption2)
      Text(nameOf(n.key)).font(.headline)
    }
    .foregroundStyle(selected == i ? Color.sea : Color.white)
    .frame(width: 54, height: 58)
    .background(selected == i ? Color.jade : Color.panel, in: RoundedRectangle(cornerRadius: 9))
    .overlay(
      RoundedRectangle(cornerRadius: 9).stroke(
        flagged ? Color.honey : .clear,
        style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
    )
    .padding(1)
  }

  @ViewBuilder private func candidates(_ note: HeardNote) -> some View {
    Button {
      listen(
        max(start, start + note.start - 0.14), min(end, start + note.start + note.length + 0.22))
    } label: {
      Label(
        playing ? "停止原声" : "听这处原声 · " + clipClock(start + note.start), systemImage: "speaker.wave.2"
      )
    }
    HStack(spacing: 8) {
      ForEach([note.key - 1, note.key, note.key + 1], id: \.self) { k in
        Button {
          stop()
          proposal = k
          s.sample(k, s.tone)
        } label: {
          Text(nameOf(k)).font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
              (proposal ?? note.key) == k ? Color.jade : Color.panel,
              in: RoundedRectangle(cornerRadius: 9)
            )
            .foregroundStyle((proposal ?? note.key) == k ? Color.sea : Color.white)
        }
        .buttonStyle(.plain)
      }
    }
    HStack {
      Button("恢复原音") {
        notes[selected] = originals[selected]
        reviewed.remove(selected)
        proposal = nil
      }
      Spacer()
      Button("确认 " + nameOf(proposal ?? note.key)) {
        stop()
        notes[selected].key = proposal ?? note.key
        reviewed.insert(selected)
        proposal = nil
        if let next = uncertain.first(where: { $0 > selected }) ?? uncertain.first { select(next) }
      }.fontWeight(.semibold)
    }.buttonStyle(.borderless)
  }

  private func advanced(_ note: HeardNote) -> some View {
    DisclosureGroup("高级修订") {
      Stepper(
        "候选音高 · " + nameOf(proposal ?? note.key),
        value: Binding(
          get: { proposal ?? note.key },
          set: { candidate in
            stop()
            proposal = candidate
            s.sample(candidate, s.tone)
          }
        ), in: 24...100)
      Stepper(
        "时值 · " + String(format: "%.2f 拍", note.length * bpm / 60),
        value: Binding(
          get: { max(0.25, min(16, note.length * bpm / 60)) },
          set: { notes[selected].length = $0 * 60 / bpm }
        ), in: 0.25...16, step: 0.25)
      Button(downbeat == selected ? "已设为第一拍" : "将此音对齐小节第一拍") {
        stop()
        downbeat = selected
      }.disabled(downbeat == selected)
      Text("可保留强拍前的弱起。时值最长到下一个音开始。").font(.caption).foregroundStyle(Color.fog)
    }
  }

  @ViewBuilder private var settings: some View {
    Section {
      TextField("曲名", text: $title)
      Picker("原调 · 1 =", selection: $tonic) {
        ForEach(0..<12, id: \.self) { i in Text(pitchNames[i]).tag(i) }
      }
      Stepper("\(Int(bpm)) BPM", value: $bpm, in: 40...220, step: 1)
      Toggle("简化节奏", isOn: $simplified)
      if tonic != 0 {
        Toggle("另存白键优先版 · 1 = C", isOn: $white)
        if white { Text("仍保留原调谱。练习版将整体移调，个别变化音仍需黑键。").font(.caption).foregroundStyle(Color.fog) }
      }
      Button(s.previewing ? "停止琴声" : "试听练习谱") { preview() }
        .disabled(busy || proposal != nil)
      Button {
        save()
      } label: {
        Label("保存并开始练习", systemImage: "pianokeys")
          .frame(maxWidth: .infinity, minHeight: 36)
      }.buttonStyle(.borderedProminent).foregroundStyle(Color.sea)
        .disabled(busy || proposal != nil)
      if proposal != nil { Text("请先确认所选音高，或点击其他音符放弃本次修改。").font(.caption) }
    } header: {
      Text("保存练习谱")
    } footer: {
      Text("默认按 4/4 拍整理。简化后按半拍合并密集短音。仅保存乐谱，离开后清理音频副本。")
    }
  }

  private func clipClock(_ time: Double) -> String {
    let ticks = Int((time * 100).rounded())
    return String(format: "%02d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
  }

  private func select(_ index: Int) {
    stop()
    selected = index
    proposal = nil
  }

  private func stop() {
    playerStop?.cancel()
    playerStop = nil
    player?.pause()
    playing = false
    s.stopReplay()
  }

  private func listen(_ from: Double, _ until: Double) {
    if playing {
      stop()
      return
    }
    stop()
    guard let player, until > from else { return }
    player.currentTime = from
    guard player.play() else {
      errorText = "无法播放这段录音。"
      return
    }
    playing = true
    playerStop = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64((until - from) * 1_000_000_000))
      guard !Task.isCancelled else { return }
      player.pause()
      playing = false
    }
  }

  private func updateRange(_ a: Double, _ b: Double) {
    stop()
    start = max(0, min(a, duration - 0.1))
    end = min(duration, max(start + 0.1, b))
    notes = []
    originals = []
    proposal = nil
    reviewed = []
    selected = 0
    downbeat = 0
    errorText = ""
  }

  private func cancel() {
    job?.cancel()
    busy = false
    stop()
  }

  private func load(_ url: URL, example: Bool = false) {
    cancel()
    errorText = ""
    busy = true
    job = Task { @MainActor in
      defer { if !Task.isCancelled { busy = false } }
      do {
        let local = try await Task.detached(priority: .userInitiated) { try ImportedClip(url) }
          .value
        try Task.checkCancellation()
        let audio = try AVAudioPlayer(contentsOf: local.url)
        guard audio.duration.isFinite, audio.duration > 0.1 else {
          throw Transcriber.Problem.noAudio
        }
        player = audio
        clip = local
        duration = audio.duration
        title = example ? "音阶练习" : local.title
        if example && duration > 8.75 {
          updateRange(0.75, 8.75)
        } else {
          updateRange(0, min(duration, 24))
        }
      } catch {
        if !Task.isCancelled { errorText = "无法读取，请换用已下载且可播放的 MP3、M4A、WAV 或 AAC 文件。" }
      }
    }
  }

  private func analyze() {
    guard let clip, !busy else { return }
    stop()
    errorText = ""
    busy = true
    let offset = start
    let span = end - start
    notes = []
    originals = []
    reviewed = []
    proposal = nil
    downbeat = 0
    job = Task { @MainActor in
      defer { if !Task.isCancelled { busy = false } }
      let worker = Task.detached(priority: .userInitiated) {
        try Transcriber.analyze(url: clip.url, start: offset, duration: span)
      }
      do {
        let draft = try await withTaskCancellationHandler(
          operation: { try await worker.value },
          onCancel: { worker.cancel() })
        try Task.checkCancellation()
        guard !draft.notes.isEmpty else { throw Transcriber.Problem.noMelody }
        bpm = draft.bpm
        tonic = draft.tonic
        method = draft.method
        originals = draft.notes
        notes = draft.notes
        selected = uncertain.first ?? 0
        simplified = false
        white = false
      } catch {
        if !Task.isCancelled {
          errorText = (error as? Transcriber.Problem)?.localizedDescription ?? "音频解码失败，请换一段旋律或其他文件。"
        }
      }
    }
  }

  private func arranged(simple: Bool) -> Song {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let grid = simple ? 2.0 : 4.0
    let scale = bpm / 60
    let first = notes.first?.start ?? 0
    let anchor = notes.indices.contains(downbeat) ? notes[downbeat].start : first
    let beatsBefore = ceil((anchor - first) * scale / 4) * 4
    var sequence = [Note]()
    for (i, input) in notes.enumerated() {
      let at = max(0, beatsBefore + ((input.start - anchor) * scale * grid).rounded() / grid)
      let length = max(1 / grid, (input.length * scale * grid).rounded() / grid)
      let event = Note(
        key: input.key, beat: at, length: length,
        uncertain: !reviewed.contains(i) && input.confidence < 0.7, source: start + input.start)
      if let previous = sequence.last {
        if previous.beat == at {
          if previous.length < event.length { sequence[sequence.count - 1] = event }
          continue
        }
        sequence[sequence.count - 1].length = min(previous.length, at - previous.beat)
      }
      sequence.append(event)
    }
    let stem = name.isEmpty ? "我的旋律" : name
    return Song(title: stem + (simple ? " · 简化" : ""), tonic: tonic, bpm: bpm, notes: sequence)
  }

  private func preview() {
    if s.previewing {
      stop()
      return
    }
    stop()
    var song = arranged(simple: simplified)
    if white && tonic != 0 { song = song.whiteVersion() }
    let origin = song.notes.first?.beat ?? 0
    let unit = 60 / bpm
    var events: [PlayEvent] = []
    for note in song.notes {
      let t = (note.beat - origin) * unit
      events.append(PlayEvent(time: t, key: note.key, down: true, tone: s.tone))
      events.append(
        PlayEvent(time: t + unit * note.length * 0.92, key: note.key, down: false, tone: s.tone))
    }
    s.replay(events)
  }

  private func save() {
    stop()
    guard !notes.isEmpty else { return }
    let song = arranged(simple: simplified)
    if simplified { s.add(arranged(simple: false)) }
    s.add(song)
    if white && tonic != 0 {
      let copy = song.whiteVersion()
      s.add(copy)
      s.choose(copy)
    } else {
      s.choose(song)
    }
    s.sheet = nil
  }
}
