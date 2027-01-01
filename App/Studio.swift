import AVFoundation
import Observation
import SwiftUI

enum Mode: String, CaseIterable {
  case wait = "等我弹"
  case beat = "跟节拍"
  case free = "自由弹奏"
}
enum Sheet: String, Identifiable {
  case songs, tones, importFile, report, takes, settings
  var id: String { rawValue }
}
@MainActor final class Studio: ObservableObject {
  @Published var song = Song.library[0]
  @Published var mode = Mode.wait
  @Published var sheet: Sheet?
  let audio: PianoAudio
  @Published var tone: Tone = .grand
  @Published var speed = 1.0 {
    didSet {
      guard !transient, speed != oldValue, Self.practiceSpeeds.contains(speed) else { return }
      UserDefaults.standard.set(speed, forKey: speedKey)
    }
  }
  @Published var beat = 0.0
  @Published var index = 0
  @Published var firstKey = 28
  @Published var width = 8
  @Published var beginBar = 0
  @Published var lastBar = 7
  @Published var active = false
  @Published var demo = false
  @Published var pedal = false
  @Published var recording = false
  @Published var paused = false
  @Published var swapped = false
  @Published var held = Set<Int>()
  @Published var lit = Set<Int>()
  @Published var wrong: Int?
  @Published var report: ResultCard?
  @Published var events: [PlayEvent] = []
  @Published var takes: [Take] = []
  @Published var imports: [Song] = []
  @Published var info: String?
  @Published var bluetooth = false
  @Published var useHaptic = false
  @Published var click = true
  @Published var previewing = false
  @Published var previewTime = 0.0
  @Published var currentTake: UUID?
  @Published var attempt = 0
  @Published var correct = 0
  @Published var failed = false
  @Published var waitBad: Int?
  @Published var waitHeld = false
  @Published var holdStarted = 0.0
  @Published var playlist: [PlayEvent] = []
  private var start = 0.0, previous = 0.0, lastTick = -100
  private var soundingDemoIndex: Int?
  private var pulse: Timer?
  private var saved = false, replayPos = 0, partial = false
  private var completedThisTake = 0
  private var takeID = UUID()
  private var awaitingFirstKey = false
  @Published var looping = false
  @Published var cycle = 1
  private var waits = 0
  private var lastWait = 0.0
  private var timerBase = 0.0
  private let folder = URL.documentsDirectory
  private static let practiceSpeeds: Set<Double> = [0.5, 0.75, 1]
  private var speedKey: String {
    // Built-in UUIDs are regenerated at launch. Imported scores keep their own
    // persisted UUIDs, even when two arrangements share the same display title.
    if Song.library.contains(where: { $0.id == song.id }) { return "speed.builtin." + song.title }
    return "speed.import." + song.id.uuidString
  }
  private func restoredSpeed() -> Double {
    if !transient {
      let saved = UserDefaults.standard.double(forKey: speedKey)
      if Self.practiceSpeeds.contains(saved) { return saved }
    }
    return 1
  }
  var now: Double { ProcessInfo.processInfo.systemUptime }
  var spb: Double { 60 / (song.bpm * speed) }
  var offset: Double { Double(beginBar * song.beatsPerBar) }
  var endBeat: Double { Double((lastBar + 1) * song.beatsPerBar) }
  private var firstNote: Int { beginBar == 0 ? 0 : song.lowerBound(forBeat: offset) }
  private var lastExclusive: Int {
    lastBar == song.bars - 1 ? song.notes.count : song.lowerBound(forBeat: endBeat)
  }
  var passage: [Note] { Array(song.notes[firstNote..<max(firstNote, lastExclusive)]) }
  private func note(at i: Int) -> Note? {
    let p = firstNote + i
    guard i >= 0, p < lastExclusive, song.notes.indices.contains(p) else { return nil }
    return song.notes[p]
  }
  var target: Note? { note(at: index) }
  var next: Note? { note(at: index + 1) }
  var visibleBar: Int {
    if waitHeld, let n = target {
      return min(
        lastBar, max(beginBar, Int(min(beat, n.beat + n.length - 1e-6) / Double(song.beatsPerBar))))
    }
    if (active || paused) && (demo || mode == .beat) {
      return min(lastBar, max(beginBar, Int(beat / Double(song.beatsPerBar))))
    }
    return target.map(song.bar) ?? beginBar
  }
  var keysVisible: [Int] { keys(from: firstKey, count: width) }
  var elapsed: Double { active ? max(0, now - start) : previous }
  var renderedSeconds: Double { mode == .free ? max(0, beat) * spb : max(0, beat - offset) * spb }
  var status: String {
    if demo { return "示范播放中" }
    if mode == .free { return recording ? "录制中" : "自由弹奏" }
    if beat < offset && active { return "预备  \(Int(ceil(offset-beat)))" }
    if wrong != nil { return "再试一次" }
    if paused { return "已暂停" }
    if mode == .wait && !active { return "按亮键开始" }
    if mode == .beat && !active { return "轻点开始跟拍" }
    if waitHeld { return "松手后继续" }
    return mode.rawValue
  }
  private let transient: Bool
  init(transient: Bool = false) {
    self.transient = transient
    let s = AVAudioSession.sharedInstance()
    try? s.setCategory(.playback, mode: .default)
    try? s.setPreferredIOBufferDuration(0.005)
    try? s.setActive(true)
    audio = PianoAudio()
    bluetooth = Self.bluetoothNow
    func read<T: Decodable>(_ file: String, _ fallback: T) -> T {
      guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else {
        return fallback
      }
      return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
    }
    if transient { return }
    imports = read("songs.json", [Song]())
    takes = read("takes.json", [Take]())
    useHaptic = UserDefaults.standard.bool(forKey: "haptic")
    if let old = UserDefaults.standard.string(forKey: "lastSong"),
      let s = imports.first(where: {
        $0.id.uuidString == UserDefaults.standard.string(forKey: "lastImportID")
      }) ?? (Song.library + imports).first(where: { $0.title == old })
    {
      song = s
      lastBar = s.bars - 1
      index = min(s.notes.count - 1, max(0, UserDefaults.standard.integer(forKey: "position")))
      partial = index > 0
      beat = target?.beat ?? 0
      preflight()
    }
    speed = restoredSpeed()
    rememberedTone()
    pulse = Timer(timeInterval: 1.0 / 45, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(pulse!, forMode: .common)
  }
  static var bluetoothNow: Bool {
    AVAudioSession.sharedInstance().currentRoute.outputs.contains {
      [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay].contains($0.portType)
    }
  }
  @discardableResult func save<T: Encodable>(_ object: T, _ file: String) -> Bool {
    guard !transient else { return true }
    do {
      try JSONEncoder().encode(object).write(
        to: folder.appendingPathComponent(file), options: .atomic)
      return true
    } catch {
      info = "本机保存失败，请检查剩余空间。"
      return false
    }
  }
  func remember() {
    guard !transient else { return }
    UserDefaults.standard.set(song.title, forKey: "lastSong")
    UserDefaults.standard.set(song.id.uuidString, forKey: "lastImportID")
    UserDefaults.standard.set(
      mode == .wait
        ? min(song.notes.count - 1, index + firstNote) : 0,
      forKey: "position")
  }
  func setTone(_ t: Tone) {
    tone = t
    UserDefaults.standard.set(t.rawValue, forKey: "tone." + song.title)
  }
  func rememberedTone() {
    tone = Tone(rawValue: UserDefaults.standard.integer(forKey: "tone." + song.title)) ?? .grand
  }
  func addBatch(_ songs: [Song]) -> Bool {
    let pending = Array(songs.reversed()) + imports
    guard save(pending, "songs.json") else { return false }
    imports = pending
    return true
  }
  func add(_ item: Song) {
    imports.removeAll { $0.id == item.id }
    imports.insert(item, at: 0)
    save(imports, "songs.json")
  }
  func practiceEasy(_ item: Song) {
    let easy = item.practiceVersion(.easy)
    guard !easy.notes.isEmpty else { return }
    if let previous = imports.first(where: {
      $0.isEasy && $0.title == easy.title && $0.bpm == easy.bpm && $0.tonic == easy.tonic
        && $0.beatsPerBar == easy.beatsPerBar && $0.notes == easy.notes
    }) {
      choose(previous)
    } else {
      guard addBatch([easy]) else { return }
      choose(easy)
    }
    sheet = nil
  }
  func choose(_ item: Song, as m: Mode = .wait) {
    reset()
    looping = false
    cycle = 1
    song = item
    beginBar = 0
    lastBar = song.bars - 1
    beat = 0
    mode = m
    speed = restoredSpeed()
    width = 8
    firstKey = 28
    index = 0
    rememberedTone()
    preflight()
    remember()
  }
  func range(_ a: Int, _ b: Int) {
    reset()
    beginBar = max(0, a)
    lastBar = min(song.bars - 1, max(a, b))
    beat = offset
    preflight()
  }
  func preflight() {
    guard mode != .free else { return }
    let ns = passage.map(\.key)
    for n in [8, 10] {
      if let origin = fitKeys(ns, n) {
        firstKey = origin
        width = n
        return
      }
    }
    if song.isEasy { width = 10 }
    if mode == .beat {
      mode = .wait
      info = "这段超出 10 个白键的范围。请选更短的乐句跟拍，或用「等我弹」分段换区。"
    }
    showKey()
  }
  func showKey() {
    guard held.isEmpty, mode != .free, let n = target else { return }
    if n.key < keysVisible[0] || n.key > keysVisible.last! {
      let group = song.notes[(firstNote + index)..<min(firstNote + index + 6, lastExclusive)]
      for size in stride(from: group.count, through: 1, by: -1) {
        if let i = fitKeys(group.prefix(size).map(\.key), width) {
          firstKey = i
          return
        }
      }
    }
  }
  func setMode(_ m: Mode) {
    if m == mode { return }
    reset()
    mode = m
    cycle = 1
    preflight()
  }
  func open(_ item: Sheet) {
    if active || !held.isEmpty { pause() }
    if item == .takes && !events.isEmpty && !saved { archive(nil) }
    stopReplay()
    sheet = item
  }
  func go(demo play: Bool = false) {
    if active {
      pause()
      return
    }
    guard mode == .free || !passage.isEmpty else {
      info = "这个区间没有可练习的音符。"
      return
    }
    let keepPedal = pedal && mode == .free
    if !paused || play != demo {
      if play || mode != .wait || !partial { reset() }
      demo = play
      awaitingFirstKey = mode == .free && !demo
      if keepPedal { setPedal(true) }
      if play || mode == .beat { previous = -Double(song.beatsPerBar) * spb }
    }
    if mode == .beat && !play && bluetooth {
      info = "无线输出可能延迟。可以先用「等我弹」，或换扬声器、有线耳机后再跟拍。"
      mode = .wait
      reset()
      return
    }
    active = true
    paused = false
    recording = !demo
    start = now - previous
    lastWait = now
    beat = (demo || mode == .beat) ? offset + previous / spb : (target?.beat ?? offset)
  }
  func setPedal(_ enabled: Bool) {
    pedal = enabled
    audio.pedal(enabled)
    if recording && !awaitingFirstKey { append(-1, enabled) }
  }
  private func append(_ k: Int, _ on: Bool, _ instant: Double? = nil) {
    events.append(PlayEvent(time: max(0, (instant ?? now) - start), key: k, down: on, tone: tone))
    saved = false
  }
  func down(_ key: Int) {
    guard !demo && !previewing && !held.contains(key) else { return }
    if !active && mode == .wait {
      go()
      if !active { return }
    }
    if mode == .beat && !active { return }
    let instant = now
    if mode == .beat && (instant < start || instant - start >= (endBeat - offset) * spb) { return }
    if mode == .free && recording && awaitingFirstKey {
      awaitingFirstKey = false
      start = instant
      if pedal { append(-1, true, instant) }
    }
    held.insert(key)
    audio.on(key, tone)
    if audio.lastStartError != nil { info = "音频输出启动失败，请确认声音设备后重试。" }
    if useHaptic { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.42) }
    if recording { append(key, true, instant) }
    guard mode == .wait, !waitHeld, let n = target else { return }
    attempt += 1
    if key == n.key {
      if now - lastWait > max(2, spb * 3) {
        waits += 1
        if waitBad == nil { waitBad = song.bar(n) }
      }
      wrong = nil
      waitHeld = true
      holdStarted = now
    } else {
      failed = true
      wrong = key
      if waitBad == nil { waitBad = song.bar(n) }
    }
  }
  func up(_ key: Int) {
    guard held.remove(key) != nil else { return }
    audio.off(key)
    if recording { append(key, false) }
    if key == wrong { wrong = nil }
    if mode == .wait && waitHeld && target?.key == key {
      if !failed { correct += 1 }
      completedThisTake += 1
      index += 1
      waitHeld = false
      failed = false
      lastWait = now
      remember()
      if firstNote + index >= lastExclusive {
        finish()
        return
      }
      beat = target?.beat ?? offset
    }
    if held.isEmpty && mode == .wait { showKey() }
  }
  private func silence() {
    if recording {
      for k in held { append(k, false) }
      if pedal && !awaitingFirstKey { append(-1, false) }
    }
    waitHeld = false
    held = []
    lit = []
    soundingDemoIndex = nil
    wrong = nil
    pedal = false
    audio.stop()
  }
  func pause() {
    if demo {
      reset()
      return
    }
    if active {
      previous = now - start
      paused = true
    }
    silence()
    active = false
    recording = false
    remember()
  }
  func background() {
    pause()
    stopReplay()
    if !events.isEmpty && !saved { archive(nil) }
  }
  func reset() {
    silence()
    if !saved && !events.isEmpty { archive(nil) }
    completedThisTake = 0
    takeID = UUID()
    awaitingFirstKey = false
    index = 0
    beat = offset
    previous = 0
    lastTick = -100
    partial = false
    active = false
    demo = false
    paused = false
    recording = false
    events = []
    correct = 0
    attempt = 0
    waitBad = nil
    waits = 0
    failed = false
    saved = false
    showKey()
  }
  func archive(_ card: ResultCard?) {
    guard !saved || card != nil, events.contains(where: { $0.key >= 0 && $0.down }) else { return }
    let take = Take(
      id: takeID, title: mode == .free ? "自由弹奏" : song.title, events: events, report: card)
    takes.removeAll { $0.id == takeID }
    takes.insert(take, at: 0)
    currentTake = take.id
    save(takes, "takes.json")
    saved = true
  }
  func finish() {
    if demo {
      reset()
      return
    }
    if active { pause() }
    let ns = passage
    let full = beginBar == 0 && lastBar == song.bars - 1 && !partial
    var card: ResultCard
    if mode == .beat {
      var section = song
      section.notes = ns
      var hits: [Strike] = []
      var starts = [Int: Int]()
      for e in events where e.key >= 0 {
        if e.down {
          starts[e.key] = hits.count
          hits.append(.init(key: e.key, beat: offset + e.time / spb, length: 0))
        } else if let j = starts.removeValue(forKey: e.key) {
          hits[j].length = max(0, e.time / spb + offset - hits[j].beat)
        }
      }
      card = Judge.evaluate(
        section, hits: hits, secondsPerBeat: spb,
        whole: full && previous / spb + offset >= endBeat - 0.01)
    } else if mode == .wait {
      let p = Int((Double(correct) * 100 / Double(max(1, completedThisTake))).rounded())
      card = ResultCard(
        title: "慢练完成", message: waitBad.map { "第 \($0+1) 小节可以再慢练一遍。" } ?? "顺利弹完了！可以试试跟着节拍演奏。",
        values: ["\(p)%", "\(attempt) 次", "\(waits) 次"], retry: waitBad)
    } else {
      card = ResultCard(title: "自由弹奏", message: "回听这遍演奏，或换一个音色另存。", values: [])
    }
    currentTake = nil
    archive(card)
    report = card
    let repeatNow = looping && mode != .free
    reset()
    remember()
    if repeatNow {
      cycle += 1
      go()
    } else {
      sheet = .report
    }
  }
  func tick() {
    if previewing {
      previewTime = now - timerBase
      while replayPos < playlist.count && playlist[replayPos].time <= previewTime {
        let e = playlist[replayPos]
        replayPos += 1
        if e.key == -1 {
          audio.pedal(e.down)
        } else if e.down {
          audio.on(e.key, e.tone)
        } else {
          audio.off(e.key)
        }
      }
      if replayPos == playlist.count && previewTime > (playlist.last?.time ?? 0) + 1.1 {
        stopReplay()
      }
      return
    }
    guard active else { return }
    if !demo && mode != .beat {
      if mode == .free {
        let next = awaitingFirstKey ? 0 : elapsed / spb
        if Int(next * spb) != Int(beat * spb) { beat = next }
      } else if waitHeld, let n = target {
        beat = n.beat + min(n.length, (now - holdStarted) / spb)
      }
      return
    }
    beat = offset + (now - start) / spb
    if beat >= endBeat {
      finish()
      return
    }
    let b = Int(floor(beat))
    if b != lastTick {
      lastTick = b
      if click || beat < offset { audio.click() }
    }
    if beat < offset { return }
    while let following = next, beat >= following.beat { index += 1 }
    if demo, let n = target {
      showKey()
      // A timer tick can skip the short gap between two attacks of the same
      // key. Compare score positions so a repeated pitch always retriggers.
      let sounding = beat >= n.beat && beat < n.beat + n.length * 0.92
      let position = sounding ? index : nil
      guard position != soundingDemoIndex else { return }
      for key in lit { audio.off(key) }
      if sounding { audio.on(n.key, tone) }
      lit = sounding ? [n.key] : []
      soundingDemoIndex = position
    }
  }
  func replay(_ data: [PlayEvent]) {
    stopReplay()
    playlist = data
    replayPos = 0
    timerBase = now
    previewTime = 0
    previewing = true
  }
  func stopReplay() {
    if previewing { audio.stop() }
    previewing = false
    playlist = []
    previewTime = 0
  }
  func sample(_ k: Int, _ t: Tone) {
    replay([
      .init(time: 0, key: k, down: true, tone: t), .init(time: 0.72, key: k, down: false, tone: t),
    ])
  }
}
