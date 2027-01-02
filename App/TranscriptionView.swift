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

/// Keep the temporary source alive for as long as the player can seek in it.
private struct VocalTrack {
  let preview: VocalPreview
  let audio: AVAudioPlayer
  init(_ preview: VocalPreview) throws {
    self.preview = preview
    audio = try AVAudioPlayer(contentsOf: preview.url)
  }
}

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
  @ImportState private var activeAudio: Audition?
  @ImportState private var vocalTrack: VocalTrack?
  @ImportState private var title = ""
  @ImportState private var tonic = 0
  @ImportState private var bpm = 100.0
  @ImportState private var editor = MelodyEdit()
  @ImportState private var method = ""
  @ImportState private var proposal: Int?
  @ImportState private var white = false
  @ImportState private var meter = 4
  @ImportState private var sourceType: Transcriber.Source = .mix
  @ImportState private var enhanceMix = true
  @ImportState private var separateVocals = false
  private var useVocals: Bool { sourceType == .mix && enhanceMix && separateVocals }
  @ImportState private var density = PracticeDensity.easy
  @ImportState private var flaggedCount = 0
  @ImportState private var detailed: Song?
  @ImportState private var practice: Song?
  @ImportState private var peaks = [Float]()
  @ImportState private var waveJob: Task<Void, Never>?
  @ImportState private var playhead: Double?
  @ImportState private var progress: Double?
  @ImportState private var ticket = UUID()
  @ImportState private var confirmReset = false
  @ImportState private var editingNotes = false
  @ImportState private var previewOrigin: Double?
  @ImportState private var compareFrom = 0.0
  @ImportState private var wholeComparison = false
  private var comparisonLength: Double { wholeComparison ? end - start : 12 }
  @ImportState private var hasExample = false
  @ImportState private var slow = false
  private var selected: Int { editor.selected }
  private var note: HeardNote? { editor.focus }
  private var uncertain: [Int] { editor.flagged }

  var body: some View {
    Form {
      if let practice, let detailed {
        summary(practice, detailed)
        if !errorText.isEmpty { Text(errorText).foregroundStyle(Color.honey) }
        correction
        scoreSettings
      } else {
        importer
        if busy {
          Section {
            if let progress {
              ProgressView(value: progress) {
                HStack {
                  Text(useVocals ? "正在分离人声并识谱" : "正在识别旋律")
                  Spacer()
                  Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
              }
            } else {
              ProgressView("正在打开音频…")
            }
            Button("取消") { cancel() }
          }
        }
        if !errorText.isEmpty { Text(errorText).foregroundStyle(Color.honey) }
      }
    }
    .navigationTitle(practice == nil ? "导入与选段" : "试听练习谱")
    .tint(.jade)
    .confirmationDialog("重新选段将放弃当前校对", isPresented: $confirmReset, titleVisibility: .visible) {
      Button("放弃校对并返回", role: .destructive) { returnToAudio() }
      Button("继续校对", role: .cancel) {}
    }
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
    .onChange(of: density) { _, level in
      rebuild()
    }
    .onChange(of: tonic) { _, _ in rebuild() }
    .onChange(of: bpm) { _, _ in rebuild() }
    .onChange(of: meter) { _, _ in rebuild() }
    .onChange(of: white) { _, _ in rebuild() }
    .onChange(of: s.previewing) { _, active in if !active { previewOrigin = nil } }
    .onDisappear {
      cancel()
      waveJob?.cancel()
      player = nil
      clip = nil
    }
  }

  @ViewBuilder private var importer: some View {
    Section {
      Button {
        stop()
        picking = true
      } label: {
        Label(clip == nil ? "从「文件」选择音频" : "更换音频", systemImage: "doc.badge.plus")
      }
      if clip == nil, let mix = Bundle.main.url(forResource: "伴奏练习", withExtension: "mp3") {
        Button {
          load(mix)
        } label: {
          Label("试用带伴奏旋律 · 20 秒", systemImage: "music.note.list")
        }
      }
      if clip == nil, let demo = Bundle.main.url(forResource: "duoprobe", withExtension: "mp3") {
        Button {
          load(demo, example: true)
        } label: {
          Label("试用内置音频 · 上下行音阶", systemImage: "music.note")
        }
      }
    } header: {
      Text("本机识谱")
    } footer: {
      if clip == nil { Text("支持 MP3、M4A、WAV 和 AAC。音频只在本机分析。") }
    }
    .disabled(busy)
    if let clip {
      Section {
        LabeledContent(hasExample ? "示例音阶" : clip.title, value: clipClock(duration)).lineLimit(1)
        Picker("识别方式", selection: $sourceType) {
          ForEach(Transcriber.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        if sourceType == .mix {
          Toggle("增强旋律识别", isOn: $enhanceMix)
            .accessibilityHint("根据整句旋律挑选音符。关闭后使用原来的快速识别。")
          if enhanceMix {
            Toggle(isOn: $separateVocals) {
              VStack(alignment: .leading, spacing: 3) {
                Text("人声分离")
                Text("先压低伴奏再识别歌声。纯音乐请关闭。")
                  .font(.caption).foregroundStyle(Color.fog)
              }
            }
          }
        }
        VStack(spacing: 5) {
          ClipOverview(
            peaks: peaks, duration: duration, start: start, end: end, playhead: playhead,
            onRange: updateRange)
          HStack {
            Text(clipClock(start))
            Spacer()
            Text(String(format: "%.1f 秒", end - start)).foregroundStyle(Color.jade)
            Spacer()
            Text(clipClock(end))
          }.font(.caption.monospacedDigit())
        }
        HStack {
          Button(activeAudio == .source ? "停止" : "试听选段") { listen(start, end) }
          Spacer()
          Button("选 30 秒") {
            let a = min(start, max(0, duration - 30))
            updateRange(a, min(duration, a + 30))
          }.disabled(duration <= 30)
          Spacer()
          Button("全曲") { updateRange(0, duration) }
        }.buttonStyle(.borderless)
        DisclosureGroup("精调起止时间") {
          Stepper(
            "起点  " + clipClock(start),
            value: Binding(get: { start }, set: { updateRange($0, end) }),
            in: 0...max(0, end - 0.10), step: 0.1)
          Stepper(
            "终点  " + clipClock(end), value: Binding(get: { end }, set: { updateRange(start, $0) }),
            in: min(duration, start + 0.1)...duration, step: 0.1)
        }.font(.subheadline.monospacedDigit())
        Button {
          analyze()
        } label: {
          Label("识别这段旋律", systemImage: "waveform").frame(maxWidth: .infinity, minHeight: 36)
        }.buttonStyle(.borderedProminent).foregroundStyle(Color.sea).disabled(end - start < 0.099)
      } header: {
        Text("拖动两端选段，拖动中间平移")
      } footer: {
        if useVocals {
          Text("在本机处理，耗时会更长。分离后可能仍有伴奏，可先选 30 秒试听。")
        } else if sourceType == .solo {
          Text("适合哼唱、清唱或单音独奏。默认保留细节，可在识别后简化。")
        } else if enhanceMix {
          Text("在本机按乐句挑选旋律，保留原音区和节奏。和声或伴奏可能被选中，识别后可与原声合听。")
        } else {
          Text("快速识别适合旋律突出的片段。若伴奏干扰较多，可打开增强旋律识别。")
        }
      }.disabled(busy)
    }
  }

  private func summary(_ song: Song, _ full: Song) -> some View {
    Section {
      HStack {
        Text(title.isEmpty ? "我的旋律" : title).lineLimit(1).font(.headline)
        Spacer()
        Button("重新选段") {
          if editor.hasEdits || proposal != nil { confirmReset = true } else { returnToAudio() }
        }.font(.subheadline).buttonStyle(.borderless)
      }
      Picker("谱面难度", selection: $density) {
        ForEach(PracticeDensity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          if density != .detail {
            Text("\(full.notes.count) 音").foregroundStyle(Color.fog)
            Image(systemName: "arrow.right").font(.caption)
          }
          Text("\(song.notes.count) 音").font(.headline).foregroundStyle(Color.jade)
          Spacer()
          Text("\(song.bars) 小节 · \(song.label)").font(.subheadline)
        }
        Text(density.hint).font(.caption).foregroundStyle(Color.fog)
        if flaggedCount * 3 >= song.notes.count && flaggedCount > 0 {
          Text("有 \(flaggedCount) 个音待核对，可能混入伴奏。建议先合听。")
            .font(.caption).foregroundStyle(Color.honey)
        }
        PracticeStrip(song: song, index: playingIndex(song), from: compareFrom) { index in
          if let source = song.notes[index].source {
            stop()
            if let raw = editor.rows.firstIndex(where: {
              abs(start + $0.note.start - source) < 0.001
            }) {
              editor.select(raw)
              compareFrom = max(start, source - 0.25)
              proposal = nil
              editingNotes = true
            }
            s.sample(song.notes[index].key, s.tone)
          }
        }
      }
      comparison(song, full)
      Toggle("保存后慢练 · " + (bpm > 120 ? "0.5×" : "0.75×"), isOn: $slow)
      Button {
        save()
      } label: {
        Label("保存并开始练习", systemImage: "pianokeys").frame(maxWidth: .infinity, minHeight: 36)
      }.buttonStyle(.borderedProminent).foregroundStyle(Color.sea)
        .disabled(proposal != nil || song.notes.isEmpty)
      if proposal != nil { Text("请确认候选音，或选其他音符放弃修改。").font(.caption) }
    } header: {
      Text(method + "  ·  " + String(format: "%.1f BPM", bpm))
    } footer: {
      Text(density == .detail && !white ? "点简谱里的音可以试听和修订。虚线表示存疑。" : "点简谱里的音可以修订。保存时也会保留原调详细谱。")
    }
  }

  @ViewBuilder private var correction: some View {
    Section {
      DisclosureGroup(isExpanded: $editingNotes) {
        HStack {
          Button("撤销") { edit { $0.undo() } }.disabled(!editor.canUndo)
          Button("重做") { edit { $0.redo() } }.disabled(!editor.canRedo)
          Spacer()
          Button("下一个存疑音") {
            stop()
            proposal = nil
            editor.nextFlag()
          }.disabled(uncertain.isEmpty)
        }.buttonStyle(.borderless).font(.subheadline)
        if let note {
          HStack {
            Button {
              select(selected - 1)
            } label: {
              Image(systemName: "chevron.left").frame(width: 36, height: 38)
            }.disabled(selected == 0)
            Spacer()
            Text("第 \(selected+1) / \(editor.rows.count) 音 · " + nameOf(note.key))
              .font(.subheadline.monospacedDigit()).foregroundStyle(
                editor.rows[selected].flagged ? Color.honey : Color.jade)
            Spacer()
            Button {
              select(selected + 1)
            } label: {
              Image(systemName: "chevron.right").frame(width: 36, height: 38)
            }.disabled(selected + 1 >= editor.rows.count)
          }.buttonStyle(.borderless)
          Button {
            listen(
              max(start, start + note.start - 0.14),
              min(end, start + note.start + note.length + 0.22))
          } label: {
            Label(
              activeAudio == .source ? "停止原声" : "听这处原声 · " + clipClock(start + note.start),
              systemImage: "speaker.wave.2")
          }
          HStack(spacing: 7) {
            ForEach(
              [note.key - 1, note.key, note.key + 1].filter { (24...100).contains($0) }, id: \.self
            ) { k in
              Button {
                propose(k)
              } label: {
                Text(nameOf(k)).font(.headline).frame(maxWidth: .infinity, minHeight: 42)
                  .background(
                    (proposal ?? note.key) == k ? Color.jade : Color.panel,
                    in: RoundedRectangle(cornerRadius: 10)
                  )
                  .foregroundStyle((proposal ?? note.key) == k ? Color.sea : Color.white)
              }.buttonStyle(.plain)
            }
          }
          HStack {
            Button("恢复音高") { edit { $0.revertPitch() } }
            Spacer()
            Button("确认 " + nameOf(proposal ?? note.key)) {
              let value = proposal ?? note.key
              let flagged = editor.rows[selected].flagged
              edit {
                $0.usePitch(value)
                if flagged { $0.nextFlag() }
              }
            }.bold()
          }.buttonStyle(.borderless)
          HStack {
            Button("拆成两音") { edit { $0.split() } }.disabled(note.length < 0.15)
            Spacer()
            Button("合并后音") { edit { $0.joinNext() } }.disabled(selected + 1 >= editor.rows.count)
            Spacer()
            Button("删音", role: .destructive) { edit { $0.remove() } }.disabled(
              editor.rows.count == 1)
          }.buttonStyle(.borderless).disabled(proposal != nil)
          Stepper(
            "音高 · " + nameOf(proposal ?? note.key),
            value: Binding(get: { proposal ?? note.key }, set: { propose($0) }), in: 24...100)
          Stepper(
            "时值 · " + String(format: "%.2f 拍", note.length * bpm / 60),
            onIncrement: {
              let t = note.length + 15 / bpm
              edit { $0.resize(t) }
            },
            onDecrement: {
              let t = note.length - 15 / bpm
              edit { $0.resize(t) }
            }
          ).disabled(proposal != nil)
          Button(editor.downbeat == selected ? "已设为第一拍" : "将此音对齐小节第一拍") {
            edit { $0.align() }
          }.disabled(editor.downbeat == selected || proposal != nil)
        }
      } label: {
        Label("校对详细谱 · \(uncertain.count) 个存疑音", systemImage: "pencil")
      }
    } footer: {
      if editingNotes { Text("先修订详细谱，再按难度筛选。合并会保留前音的音高。未确认的存疑音可能影响整曲评分。") }
    }
  }

  private var scoreSettings: some View {
    Section("曲名与节拍") {
      TextField("曲名", text: $title)
      Picker("原调 · 1 =", selection: $tonic) {
        ForEach(0..<12, id: \.self) { i in Text(pitchNames[i]).tag(i) }
      }
      if tonic != 0 { Toggle("另存白键优先版 · 1 = C", isOn: $white) }
      Picker("拍号", selection: $meter) {
        ForEach([2, 3, 4], id: \.self) { Text("\($0)/4").tag($0) }
      }
      Stepper(String(format: "%.1f BPM", bpm), value: $bpm, in: 40...220, step: 1)
      HStack {
        Button("减半") { bpm /= 2 }.disabled(bpm < 80)
        Spacer()
        Button("加倍") { bpm *= 2 }.disabled(bpm > 110)
      }.buttonStyle(.borderless)
    }
  }

  private func clipClock(_ time: Double) -> String {
    let ticks = Int((max(0, time) * 100).rounded())
    return String(format: "%02d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
  }
  private func select(_ i: Int) {
    stop()
    proposal = nil
    editor.select(i)
  }
  private func propose(_ key: Int) {
    stop()
    proposal = key
    s.sample(key, s.tone)
  }
  private func edit(_ op: (inout MelodyEdit) -> Void) {
    proposal = nil
    op(&editor)
    rebuild()
  }
  private func rebuild() {
    guard !editor.rows.isEmpty else { return }
    stop()
    let full = editor.arrange(
      name: title, bpm: bpm, tonic: tonic, simple: false, start: start, meter: meter)
    let level = full.practiceVersion(density)
    detailed = full
    practice = white && tonic != 0 ? level.whiteVersion() : level
    flaggedCount = level.notes.filter(\.uncertain).count
  }
  private func returnToAudio() {
    stop()
    vocalTrack = nil
    editor = MelodyEdit()
    practice = nil
    detailed = nil
    proposal = nil
    editingNotes = false
    errorText = ""
  }
  private func stop() {
    playerStop?.cancel()
    playerStop = nil
    player?.pause()
    player?.volume = 1
    vocalTrack?.audio.pause()
    activeAudio = nil
    playhead = nil
    previewOrigin = nil
    s.stopReplay()
  }
  private func listen(_ from: Double, _ until: Double, mode: Audition = .source) {
    if activeAudio == mode {
      stop()
      return
    }
    stop()
    // Only the vocal excerpt starts at the selection boundary. Sheet highlights,
    // the comparison slider and the original player all use source-file seconds.
    let origin = mode == .vocals ? start : 0
    guard let audio = mode == .vocals ? vocalTrack?.audio : player, until > from else { return }
    audio.currentTime = max(0, from - origin)
    audio.volume = mode == .together ? 0.38 : 1
    guard audio.play() else {
      audio.volume = 1
      errorText = "无法播放这段录音。"
      return
    }
    activeAudio = mode
    playhead = from
    playerStop = Task { @MainActor in
      while !Task.isCancelled && audio.isPlaying && audio.currentTime + origin < until {
        playhead = audio.currentTime + origin
        try? await Task.sleep(nanoseconds: 40_000_000)
      }
      guard !Task.isCancelled else { return }
      audio.pause()
      audio.volume = 1
      if mode == .together { s.stopReplay() }
      activeAudio = nil
      playhead = nil
    }
  }
  private func updateRange(_ a: Double, _ b: Double) {
    guard !busy || clip != nil else { return }
    stop()
    vocalTrack = nil
    start = max(0, min(a, duration - 0.1))
    end = min(duration, max(start + 0.1, b))
    errorText = ""
  }
  private func cancel() {
    ticket = UUID()
    job?.cancel()
    job = nil
    progress = nil
    busy = false
    stop()
    vocalTrack = nil
  }
  private func load(_ url: URL, example: Bool = false) {
    cancel()
    busy = true
    errorText = ""
    job = Task { @MainActor in
      defer { if !Task.isCancelled { busy = false } }
      do {
        let worker = Task.detached(priority: .userInitiated) { try ImportedClip(url) }
        let local = try await withTaskCancellationHandler(
          operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        let audio = try AVAudioPlayer(contentsOf: local.url)
        guard audio.duration.isFinite, audio.duration > 0.1 else {
          throw Transcriber.Problem.noAudio
        }
        player = audio
        clip = local
        duration = audio.duration
        hasExample = example
        let base = example ? "音阶练习" : local.title
        let names = Set(s.imports.map(\.title))
        title = base
        var suffix = 1
        while names.contains(title) || PracticeDensity.allCases.contains(where: {
          names.contains(title + " · " + $0.rawValue)
        }) {
          suffix += 1
          title = base + "（\(suffix)）"
        }
        sourceType = example ? .solo : .mix
        separateVocals = false
        if example && duration >= 8.75 { updateRange(0.75, 8.75) } else { updateRange(0, duration) }
        peaks = []
        waveJob?.cancel()
        waveJob = Task { @MainActor in
          let reader = Task.detached(priority: .utility) { try ClipWaveform.read(url: local.url) }
          let values = try? await withTaskCancellationHandler(
            operation: { try await reader.value }, onCancel: { reader.cancel() })
          if !Task.isCancelled, local === clip { peaks = values ?? [] }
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
    progress = 0
    let offset = start
    let span = end - start
    let kind = sourceType
    let enhanced = enhanceMix
    let isolate = useVocals
    let id = UUID()
    ticket = id
    let update: @Sendable (Double) -> Void = { fraction in
      Task { @MainActor in
        if ticket == id && busy { progress = max(progress ?? 0, fraction) }
      }
    }
    job = Task { @MainActor in
      defer {
        if !Task.isCancelled {
          busy = false
          progress = nil
        }
      }
      let worker = Task.detached(priority: .userInitiated) {
        try Transcriber.analyze(
          url: clip.url, start: offset, duration: span, sourceType: kind, enhanceMix: enhanced,
          separateVocals: isolate, progress: update)
      }
      do {
        let draft = try await withTaskCancellationHandler(
          operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        guard !draft.notes.isEmpty else { throw Transcriber.Problem.noMelody }
        if let preview = draft.vocalPreview {
          vocalTrack = try? VocalTrack(preview)
          if vocalTrack == nil { errorText = "人声试听暂不可用，可用原声和琴声核对。" }
        }
        editor = MelodyEdit(notes: draft.notes, span: span, phase: draft.beatPhase)
        bpm = draft.bpm
        tonic = draft.tonic
        method = draft.method
        meter = 4
        white = false
        density = kind == .mix ? .easy : .detail
        slow = false
        compareFrom = start
        wholeComparison = false
        rebuild()
      } catch {
        if !Task.isCancelled {
          errorText = (error as? Transcriber.Problem)?.localizedDescription ?? "音频解码失败，请换一段旋律或其他文件。"
        }
      }
    }
  }
  private var speed: Double { slow ? (bpm > 120 ? 0.5 : 0.75) : 1 }
  private enum Audition { case source, vocals, piano, together }

  private func comparison(_ song: Song, _ full: Song) -> some View {
    VStack(spacing: 9) {
      HStack {
        if end - start > 12 {
          Button(wholeComparison ? "听到底" : "听 12 秒") {
            stop()
            wholeComparison.toggle()
          }.font(.caption.bold()).buttonStyle(.borderless)
        } else {
          Text("原速对照").font(.caption.bold())
        }
        Text("\(clipClock(compareFrom).prefix(5)) – \(clipClock(min(end, compareFrom + comparisonLength)).prefix(5))")
          .font(.caption.monospacedDigit()).foregroundStyle(Color.fog)
        Spacer()
        if end - start > 12 {
          Button("找清晰乐句") {
            stop()
            compareFrom = full.comparisonStart(start: start, end: end, span: 12)
          }.font(.caption.bold()).buttonStyle(.borderless)
        }
      }
      if end - start > 12 {
        Slider(value: Binding(get: { compareFrom }, set: { time in
          stop()
          compareFrom = time
        }), in: start...max(start + 0.01, end - 0.1))
          .accessibilityLabel("对照起点").accessibilityValue(clipClock(compareFrom))
      }
      VStack(spacing: 0) {
        if vocalTrack != nil {
          HStack {
            compareButton("原声", mode: .source, icon: "speaker.wave.2", song: song)
            compareButton("人声", mode: .vocals, icon: "mic", song: song)
          }
        }
        HStack {
          if vocalTrack == nil {
            compareButton("原声", mode: .source, icon: "speaker.wave.2", song: song)
          }
          compareButton("琴声", mode: .piano, icon: "pianokeys", song: song)
          compareButton("合听", mode: .together, icon: "waveform", song: song)
            .accessibilityHint("原声和琴声同时播放")
        }
      }.buttonStyle(.borderless).font(.subheadline.bold())
      if song.shift != 0 {
        Text("已移调，琴声会与原声不同。关闭白键优先可还原音高。")
          .font(.caption).foregroundStyle(Color.honey)
      } else {
        Text("原速对照，慢练设置只在保存后生效。").font(.caption).foregroundStyle(Color.fog)
      }
      if !wholeComparison && !song.notes.isEmpty && song.comparisonNotes(
        from: compareFrom, until: min(end, compareFrom + comparisonLength)).isEmpty
      {
        Text("这段没有识别到旋律，试试移动对照起点。").font(.caption).foregroundStyle(Color.honey)
      }
    }
  }
  private func compareButton(_ text: String, mode: Audition, icon: String, song: Song) -> some View {
    let isOn = activeAudio == mode
      || (activeAudio == nil && mode == .piano && previewOrigin != nil && s.previewing)
    return Button {
      if isOn { stop() } else { compare(song, mode: mode) }
    } label: {
      Label(isOn ? "停止" : text, systemImage: isOn ? "stop.fill" : icon)
        .frame(maxWidth: .infinity, minHeight: 44)
    }.disabled(proposal != nil && (mode == .piano || mode == .together))
  }
  private func compare(_ song: Song, mode: Audition) {
    stop()
    errorText = ""
    let from = compareFrom
    let until = min(end, from + comparisonLength)
    guard until > from else { return }
    if mode == .source || mode == .vocals { listen(from, until, mode: mode); return }
    let unit = 60 / bpm
    var events = [PlayEvent]()
    for note in song.comparisonNotes(from: from, until: until) {
      events.append(.init(time: note.beat * unit, key: note.key, down: true, tone: s.tone))
      events.append(.init(time: (note.beat + note.length) * unit, key: note.key, down: false, tone: s.tone))
    }
    guard !events.isEmpty else {
      errorText = "这段没有可试听的音符，请移动起点。"
      return
    }
    if mode == .together {
      listen(from, until, mode: mode)
      guard activeAudio == .together else { return }
    }
    previewOrigin = from
    s.replay(events)
  }
  private func playingIndex(_ song: Song) -> Int? {
    if let t = playhead { return song.soundingNote(at: t) }
    if let origin = previewOrigin, s.previewing {
      return song.soundingNote(at: origin + s.previewTime)
    }
    return nil
  }
  private func save() {
    guard proposal == nil else { return }
    rebuild()
    guard let full = detailed, let song = practice, !song.notes.isEmpty else { return }
    var pending = [full]
    if density != .detail && white && tonic != 0 { pending.append(full.practiceVersion(density)) }
    if song.id != full.id { pending.append(song) }
    guard s.addBatch(pending) else {
      errorText = s.info ?? "保存失败，请检查本机空间。"
      s.info = nil
      return
    }
    s.choose(song)
    s.speed = speed
    s.sheet = nil
  }
}

/// A compact, bar-labelled preview of the actual notes that will be saved.
private struct PracticeStrip: View {
  let song: Song
  let index: Int?
  let from: Double
  let select: (Int) -> Void
  private var firstVisible: Int {
    if let sounding = song.soundingNote(at: from) { return sounding }
    let beat = (from - (song.sourceBeatZero ?? from)) * song.bpm / 60
    return min(song.lowerBound(forBeat: beat), max(0, song.notes.count - 1))
  }
  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: 6) {
          ForEach(song.notes.indices, id: \.self) { i in
            cell(i).id(i)
          }
        }.padding(.vertical, 3)
      }.frame(height: 90)
        .onChange(of: index) { _, i in if let i { proxy.scrollTo(i, anchor: .center) } }
        .onChange(of: firstVisible) { _, note in
          if !song.notes.isEmpty { proxy.scrollTo(note, anchor: .leading) }
        }
        .onChange(of: song.id) { _, _ in
          if !song.notes.isEmpty { proxy.scrollTo(firstVisible, anchor: .leading) }
        }
    }
  }
  private func cell(_ i: Int) -> some View {
    let n = song.notes[i]
    let numeral = song.numeral(n)
    let bar = song.bar(n)
    let first = i == 0 || song.bar(song.notes[i - 1]) != bar
    let active = index == i
    return Button {
      select(i)
    } label: {
      VStack(spacing: 2) {
        Text(first ? "第 \(bar+1) 节" : " ").font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
        Text(numeral.0).font(.system(size: 21, weight: .bold, design: .rounded))
          .overlay(alignment: numeral.1 > 0 ? .top : .bottom) {
            if numeral.1 != 0 {
              Text(String(repeating: "•", count: min(3, abs(numeral.1)))).font(.caption2.bold())
                .offset(y: numeral.1 > 0 ? -6 : 6)
            }
          }.frame(height: 35)
        Text(nameOf(n.key)).font(.caption2)
      }
      .frame(width: 52, height: 80)
      .foregroundStyle(active ? Color.sea : Color.white)
      .background(active ? Color.jade : Color.panel, in: RoundedRectangle(cornerRadius: 9))
      .overlay(
        RoundedRectangle(cornerRadius: 9).stroke(
          n.uncertain ? Color.honey : Color.clear, style: StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
      )
    }.buttonStyle(.plain).accessibilityLabel(
      "第 \(bar+1) 小节，\(nameOf(n.key))" + (n.uncertain ? "，存疑" : ""))
  }
}
