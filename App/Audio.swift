import AVFoundation
import Foundation
import os
import simd

enum Tone: Int, CaseIterable, Codable, Identifiable {
  case grand, upright, electric, box, strings, guitar
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .grand: return "三角钢琴"
    case .upright: return "立式钢琴"
    case .electric: return "电钢琴"
    case .box: return "八音盒"
    case .strings: return "弦乐合奏"
    case .guitar: return "清音吉他"
    }
  }
  fileprivate var program: UInt8 {
    switch self {
    case .grand: return 0
    case .upright: return 1
    case .electric: return 4
    case .box: return 10
    case .strings: return 48
    case .guitar: return 27
    }
  }
}

struct PlayEvent: Codable {
  var time: Double
  var key: Int  // MIDI 0...127. -1 is the sustain pedal.
  var down: Bool
  var tone: Tone
}

// A bank of damped partials. The live audio callback only rotates the eight
// oscillators in parallel. Trigonometry and preset construction happen up front.
private let pianoRate = 48_000.0

private struct Patch {
  var real = SIMD8<Float>.zero
  var imaginary = SIMD8<Float>.zero
  var amplitude = SIMD8<Float>.zero
  var attackStep: Float
  var releaseFactor: Float
  var heldFrames: Int

  init(_ key: Int, _ tone: Tone, tick: Bool = false) {
    let frequency = tick ? 1570 : 440 * exp2(Double(key - 69) / 12)
    let ratios: [Double]
    let levels: [Double]
    let attack: Double
    let release: Double
    let decay: Double
    if tick {
      ratios = [1, 1.8, 2.6]
      levels = [0.18, 0.05, 0.022]
      attack = 0.0006
      release = 0.006
      decay = 0.009
    } else {
      switch tone {
      case .grand:
        ratios = [1, 1.0009, 2.0008, 3.003, 4.007, 5.014, 6.023, 8.054]
        levels = [0.135, 0.067, 0.086, 0.04, 0.022, 0.013, 0.011, 0.007]
        attack = 0.0022
        release = 0.052
        decay = 2.4
      case .upright:
        ratios = [1, 0.997, 2.001, 2.006, 3.005, 4.012, 5.024, 7.057]
        levels = [0.126, 0.067, 0.061, 0.042, 0.051, 0.022, 0.015, 0.011]
        attack = 0.0025
        release = 0.039
        decay = 1.55
      case .electric:
        ratios = [1, 2, 3.001, 4, 5, 6.99, 9, 12]
        levels = [0.208, 0.02, 0.05, 0.012, 0.024, 0.008, 0.005, 0.003]
        attack = 0.004
        release = 0.052
        decay = 1.85
      case .box:
        ratios = [1, 2.002, 2.73, 4.12, 5.44, 6.81, 8.1, 9.2]
        levels = [0.17, 0.016, 0.046, 0.03, 0.018, 0.015, 0.008, 0.004]
        attack = 0.0011
        release = 0.112
        decay = 0.82
      case .strings:
        ratios = [0.996, 1.004, 1.993, 2.006, 2.995, 4, 5.003, 5.99]
        levels = [0.088, 0.088, 0.041, 0.041, 0.034, 0.027, 0.018, 0.012]
        attack = 0.046
        release = 0.091
        decay = .infinity
      case .guitar:
        ratios = [1, 2, 3, 4.0006, 5, 6.002, 7.01, 8]
        levels = [0.155, 0.09, 0.025, 0.012, 0.037, 0.025, 0.006, 0.011]
        attack = 0.0014
        release = 0.043
        decay = 1.14
      }
    }
    attackStep = 1 / Float(pianoRate * attack)
    releaseFactor = Float(exp(-1 / (pianoRate * release)))
    let life = tick ? decay : decay * min(1.45, max(0.24, pow(310 / frequency, 0.42)))
    heldFrames = life.isFinite ? Int(life * pianoRate * 9) : Int.max
    for i in ratios.indices {
      guard frequency * ratios[i] < pianoRate * 0.46 else { continue }
      let angle = 2 * Double.pi * frequency * ratios[i] / pianoRate
      let loss = exp(-pow(ratios[i], 1.25) / (life * pianoRate))
      real[i] = Float(cos(angle) * loss)
      imaginary[i] = Float(sin(angle) * loss)
      amplitude[i] = Float(levels[i])
    }
  }
}

private struct Voice {
  var key: Int
  var held = true
  var releasing = false
  var age: UInt64
  var patch: Patch
  var x: SIMD8<Float>
  var y = SIMD8<Float>.zero
  var gain: Float = 0
  var frames: Int

  init(_ key: Int, _ patch: Patch, _ age: UInt64) {
    self.key = key
    self.patch = patch
    self.age = age
    x = patch.amplitude
    frames = patch.heldFrames
  }

  mutating func mix(_ output: UnsafeMutablePointer<Float>, _ count: Int) {
    let n = min(count, frames)
    let a = patch.real
    let b = patch.imaginary
    var u = x
    var v = y
    var g = gain
    for i in 0..<n {
      g = releasing ? g * patch.releaseFactor : min(1, g + patch.attackStep)
      let t = u * a - v * b
      v = u * b + v * a
      u = t
      output[i] += simd_reduce_add(v) * g
    }
    x = u
    y = v
    gain = g
    frames -= n
    if releasing && gain < 0.0002 { frames = 0 }
  }
}

private enum Command {
  case note(Int, Tone)
  case lift(Int)
  case pedal(Bool)
  case tick, reset
}

// Mutable voice state belongs to one renderer, either a source node or a
// separate offline export. It is never edited from the UI thread.
private final class Synth {
  private static let patches = Tone.allCases.flatMap { tone in
    (0...127).map { Patch($0, tone) }
  }
  private let patches = Synth.patches
  private let tick = Patch(0, .grand, tick: true)
  private var voices: [Voice]
  private var age: UInt64 = 0
  private var sustain = false

  init() {
    var silent = Voice(0, tick, 0)
    silent.frames = 0
    voices = Array(repeating: silent, count: 40)
  }

  private func start(_ key: Int, patch: Patch) {
    // Reuse a silent slot before stealing a releasing or sustained voice.
    var slot = 0
    var best = Int.max
    for i in voices.indices {
      let v = voices[i]
      if v.frames == 0 {
        slot = i
        break
      }
      let rank = v.releasing ? 0 : (!v.held ? 1 : 2)
      if rank < best || (rank == best && v.age < voices[slot].age) {
        slot = i
        best = rank
      }
    }
    age &+= 1
    voices[slot] = Voice(key, patch, age)
  }

  func apply(_ command: Command) {
    switch command {
    case .note(let key, let tone):
      guard (0...127).contains(key) else { return }
      apply(.lift(key))
      start(key, patch: patches[tone.rawValue * 128 + key])
    case .lift(let key):
      for i in voices.indices where voices[i].key == key && voices[i].held {
        voices[i].held = false
        voices[i].releasing = !sustain
      }
    case .pedal(let down):
      sustain = down
      if !down {
        for i in voices.indices where !voices[i].held { voices[i].releasing = true }
      }
    case .tick:
      start(-2, patch: tick)
    case .reset:
      sustain = false
      for i in voices.indices { voices[i].frames = 0 }
    }
  }

  func render(_ output: UnsafeMutablePointer<Float>, frames: Int) {
    output.update(repeating: 0, count: frames)
    var sound = false
    for i in voices.indices where voices[i].frames > 0 {
      voices[i].mix(output, frames)
      sound = true
    }
    if sound {
      for i in 0..<frames {
        let v = output[i]
        output[i] = v / (1 + abs(v))
      }
    }
  }
}

private final class AudioPipe: @unchecked Sendable {
  private let synth = Synth()
  private let commands = OSAllocatedUnfairLock(initialState: [Command]())

  func post(_ command: Command) {
    commands.withLock { pending in
      if case .reset = command { pending.removeAll(keepingCapacity: true) }
      if pending.count >= 512 {
        pending.removeAll(keepingCapacity: true)
        pending.append(.reset)
      }
      pending.append(command)
    }
  }

  func render(_ data: UnsafeMutablePointer<Float>, _ count: Int) {
    // If a touch is being posted, defer its processing to the next buffer.
    // The real-time thread never waits for the sender.
    _ = commands.withLockIfAvailable { pending in
      for command in pending { synth.apply(command) }
      pending.removeAll(keepingCapacity: true)
    }
    synth.render(data, frames: count)
  }
}

final class PianoAudio {
  private let engine = AVAudioEngine()
  private let pipe = AudioPipe()
  private var ready = false
  private(set) var lastStartError: Error?

  init() {
    let pipe = self.pipe
    guard let format = AVAudioFormat(standardFormatWithSampleRate: pianoRate, channels: 1) else {
      return
    }
    let source = AVAudioSourceNode(format: format) { _, _, frames, list in
      let output = UnsafeMutableAudioBufferListPointer(list)
      guard let samples = output.first?.mData?.assumingMemoryBound(to: Float.self) else {
        return noErr
      }
      pipe.render(samples, Int(frames))
      return noErr
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    ready = true
    startIfNeeded()
  }

  private func startIfNeeded() {
    guard ready, !engine.isRunning else { return }
    do {
      engine.prepare()
      try engine.start()
      lastStartError = nil
    } catch { lastStartError = error }
  }

  func on(_ key: Int, _ tone: Tone) {
    startIfNeeded()
    if engine.isRunning { pipe.post(.note(key, tone)) }
  }
  func off(_ key: Int) { pipe.post(.lift(key)) }
  func pedal(_ down: Bool) { pipe.post(.pedal(down)) }
  func click() {
    startIfNeeded()
    if engine.isRunning { pipe.post(.tick) }
  }
  func stop() {
    pipe.post(.reset)
    engine.pause()
  }
  deinit { engine.stop() }
}

private enum ExportProblem: LocalizedError {
  case empty, malformed, unsupported, buffer, noAAC
  var errorDescription: String? {
    switch self {
    case .empty: return "还没有按键记录，请先演奏一段。"
    case .malformed: return "演奏时间或按键数据无效。"
    case .unsupported: return "请选择 M4A、WAV 或 MIDI。"
    case .buffer: return "无法创建音频缓冲区。"
    case .noAAC: return "当前系统无法编码 M4A，请改用 WAV 导出。原演奏已保留。"
    }
  }
}

extension PianoAudio {
  static func export(_ events: [PlayEvent], format: String, to url: URL) throws {
    let kind = format.lowercased()
    guard ["m4a", "wav", "mid", "midi"].contains(kind) else { throw ExportProblem.unsupported }
    guard
      events.allSatisfy({
        $0.time.isFinite && $0.time >= 0 && $0.time < Double(0x0FFF_FFFF) / 1920 - 1
          && (-1...127).contains($0.key)
      })
    else { throw ExportProblem.malformed }
    guard events.contains(where: { $0.key >= 0 && $0.down }) else { throw ExportProblem.empty }
    // Swift's stable sort preserves the original order for simultaneous
    // pedal changes and note events. Also close an interrupted last note.
    var sorted = events.sorted { $0.time < $1.time }
    var held = [Int: Tone]()
    var pedalDown = false
    for e in sorted {
      if e.key == -1 { pedalDown = e.down } else { held[e.key] = e.down ? e.tone : nil }
    }
    let end = (sorted.last?.time ?? 0) + 0.25
    for key in held.keys.sorted() {
      sorted.append(PlayEvent(time: end, key: key, down: false, tone: held[key] ?? .grand))
    }
    if pedalDown { sorted.append(PlayEvent(time: end, key: -1, down: false, tone: .grand)) }

    // Always finalize a sibling first. Never truncate an existing take.
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(UUID().uuidString).appendingPathExtension(kind)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: temporary) }
    if kind == "mid" || kind == "midi" {
      try midiData(sorted).write(to: temporary)
    } else {
      try autoreleasepool {
        try renderFile(sorted, aac: kind == "m4a", to: temporary)
      }
    }
    try Task.checkCancellation()
    try fm.moveItem(at: temporary, to: url)
  }

  private static func renderFile(_ events: [PlayEvent], aac: Bool, to url: URL) throws {
    var settings: [String: Any] = [
      AVSampleRateKey: pianoRate, AVNumberOfChannelsKey: 1,
    ]
    if aac {
      settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
      settings[AVEncoderBitRateKey] = 128_000
    } else {
      settings[AVFormatIDKey] = kAudioFormatLinearPCM
      settings[AVLinearPCMBitDepthKey] = 16
      settings[AVLinearPCMIsFloatKey] = false
      settings[AVLinearPCMIsBigEndianKey] = false
      settings[AVLinearPCMIsNonInterleaved] = false
    }
    let file: AVAudioFile
    do {
      file = try AVAudioFile(
        forWriting: url, settings: settings,
        commonFormat: .pcmFormatFloat32, interleaved: false)
    } catch  where aac && (error as NSError).code == Int(kAudioFormatUnsupportedDataFormatError) {
      throw ExportProblem.noAAC
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096),
      let output = buffer.floatChannelData?[0]
    else { throw ExportProblem.buffer }
    let synth = Synth()
    let frames = events.map { Int(($0.time * pianoRate).rounded()) }
    let endFrame = (frames.last ?? 0) + Int(1.0 * pianoRate)  // preserve release tails
    var cursor = 0
    var index = 0
    while cursor < endFrame {
      try Task.checkCancellation()
      let length = min(Int(buffer.frameCapacity), endFrame - cursor)
      var written = 0
      while written < length {
        while index < frames.count && frames[index] <= cursor + written {
          let e = events[index]
          if e.key == -1 {
            synth.apply(.pedal(e.down))
          } else {
            synth.apply(e.down ? .note(e.key, e.tone) : .lift(e.key))
          }
          index += 1
        }
        let boundary = index < frames.count ? frames[index] : endFrame
        let n = min(length - written, boundary - cursor - written)
        synth.render(output.advanced(by: written), frames: n)
        written += n
      }
      buffer.frameLength = AVAudioFrameCount(length)
      try file.write(from: buffer)
      cursor += length
    }
  }

  private static func midiData(_ events: [PlayEvent]) throws -> Data {
    // Type 0, PPQ 960 at 120 bpm. Separate channels let held notes
    // keep their original instrument when the next note changes timbre.
    var track = Data([0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20])
    var lastTick = 0
    func write(_ tick: Int, _ message: [UInt8]) {
      var delta = tick - lastTick
      lastTick = tick
      var bytes = [UInt8(delta & 0x7F)]
      while delta > 0x7F {
        delta >>= 7
        bytes.append(UInt8(delta & 0x7F) | 0x80)
      }
      track.append(contentsOf: bytes.reversed())
      track.append(contentsOf: message)
    }
    for tone in Tone.allCases { write(0, [0xC0 | UInt8(tone.rawValue), tone.program]) }
    var active = [Int: UInt8]()
    for e in events {
      try Task.checkCancellation()
      let tick = Int((e.time * 1920).rounded())
      if e.key == -1 {
        for tone in Tone.allCases {
          write(tick, [0xB0 | UInt8(tone.rawValue), 64, e.down ? 127 : 0])
        }
      } else {
        if let previous = active.removeValue(forKey: e.key) {
          write(tick, [0x80 | previous, UInt8(e.key), 0])
        }
        if e.down {
          let channel = UInt8(e.tone.rawValue)
          write(tick, [0x90 | channel, UInt8(e.key), 92])
          active[e.key] = channel
        }
      }
    }
    track.append(contentsOf: [0, 0xFF, 0x2F, 0])
    guard var size = UInt32(exactly: track.count)?.bigEndian else { throw ExportProblem.malformed }
    var file = Data("MThd".utf8)
    file.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1, 3, 0xC0])
    file.append(contentsOf: "MTrk".utf8)
    withUnsafeBytes(of: &size) { file.append(contentsOf: $0) }
    file.append(track)
    return file
  }
}
