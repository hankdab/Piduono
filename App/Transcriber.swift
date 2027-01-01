import AVFoundation
import Accelerate
import Foundation

struct HeardNote {
  var key: Int
  var start: Double  // Seconds from the start of the selected audio, before quantization.
  var length: Double
  var confidence: Double
}

struct PitchDraft {
  var notes: [HeardNote]
  var bpm: Double
  var tonic: Int  // Pitch class of jianpu 1. For minor use the relative major.
  var method: String
}

/// Offline, single predominant pitch. Does not isolate a singer from a mixed recording.
enum Transcriber {
  enum Problem: LocalizedError {
    case noAudio, noMelody
    var errorDescription: String? {
      switch self {
      case .noAudio: return "无法读取所选音频，请换用可播放的本地音乐文件。"
      case .noMelody: return "没有找到稳定的单音旋律。请选一段独唱、哼唱或单音独奏。"
      }
    }
  }

  static func analyze(url: URL, start: Double, duration: Double) throws -> PitchDraft {
    guard start.isFinite, start >= 0, duration.isFinite, duration > 0 else { throw Problem.noAudio }
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let source = try AVAudioFile(
      forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = source.processingFormat
    let rate = format.sampleRate
    guard rate >= 6000, rate <= 384000, format.channelCount > 0,
      source.length > 0, start < Double(source.length) / rate
    else { throw Problem.noAudio }
    var skip = Int(start * rate)
    let wanted = min(Double(source.length) - Double(skip), (duration * rate).rounded(.up))
    guard wanted > 0, wanted < Double(Int.max) else { throw Problem.noAudio }
    var unread = Int(wanted)
    // Decimate to roughly 11-16 kHz while reading only the selected range. Keeping only
    // pitch observations across blocks also bounds memory on a long recording.
    let step = max(1, Int(rate / 11025))
    let hz = rate / Double(step)
    let batch = step * 4096
    guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(batch))
    else {
      throw Problem.noAudio
    }
    // Seeking via framePosition can raise an Objective-C exception on streams
    // lacking a seek table (not catchable in Swift). Decode the prefix in bounded
    // blocks, without keeping or analyzing the discarded audio.
    while skip > 0 {
      try Task.checkCancellation()
      try source.read(into: chunk, frameCount: AVAudioFrameCount(min(batch, skip)))
      guard chunk.frameLength > 0 else { throw Problem.noAudio }
      skip -= Int(chunk.frameLength)
    }
    let filter = lowPass(factor: step)
    var mono = [Float]()
    var signal = [Float]()
    var frames = [Observation]()
    let tracker = Detector(rate: hz)
    let stride = max(1, Int((hz * 0.010).rounded()))
    let dt = Double(stride) / hz
    let half = tracker.size / 2
    signal = [Float](repeating: 0, count: half)
    var totalRead = 0
    while unread > 0 {
      try Task.checkCancellation()
      try source.read(into: chunk, frameCount: AVAudioFrameCount(min(unread, batch)))
      let n = Int(chunk.frameLength)
      guard n > 0, let input = chunk.floatChannelData else { break }
      unread -= n
      totalRead += n
      let offset = mono.count
      mono.append(contentsOf: UnsafeBufferPointer(start: input[0], count: n))
      mono.withUnsafeMutableBufferPointer { buf in
        let p = buf.baseAddress! + offset
        for channel in 1..<Int(format.channelCount) {
          vDSP_vadd(input[channel], 1, p, 1, p, 1, vDSP_Length(n))
        }
        var scale = 1 / Float(format.channelCount)
        vDSP_vsmul(p, 1, &scale, p, 1, vDSP_Length(n))
      }
      if unread == 0 { mono.append(contentsOf: repeatElement(0, count: filter.count - 1)) }
      if mono.count >= filter.count {
        let count = (mono.count - filter.count) / step + 1
        var reduced = [Float](repeating: 0, count: count)
        vDSP_desamp(mono, step, filter, &reduced, vDSP_Length(count), vDSP_Length(filter.count))
        signal.append(contentsOf: reduced)
        mono.removeFirst(min(mono.count, count * step))
      }
      if unread == 0 { signal.append(contentsOf: repeatElement(0, count: half)) }
      var cursor = 0
      signal.withUnsafeBufferPointer { buf in
        while cursor + tracker.size <= buf.count {
          frames.append(tracker.measure(buf.baseAddress! + cursor))
          cursor += stride
        }
      }
      signal.removeFirst(cursor)
    }
    let span = min(duration, Double(totalRead) / rate)
    let notes = segment(frames, dt: dt, duration: span)
    guard !notes.isEmpty else { throw Problem.noMelody }
    let bpm = estimateTempo(notes)
    var method = "本机单音检测 YIN · 合成数据训练的置信度模型"
    if notes.count < 3 { method += " · 音符过少，暂用 100 BPM" }
    return PitchDraft(notes: notes, bpm: bpm, tonic: relativeMajor(notes), method: method)
  }

  private static func lowPass(factor: Int) -> [Float] {
    if factor == 1 { return [1] }
    let r = factor * 5
    let cutoff = 0.43 / Double(factor)
    let taps = (-r...r).map { i -> Double in
      let x = Double(i) * Double.pi
      let sinc = i == 0 ? 2 * cutoff : sin(2 * cutoff * x) / x
      return sinc * (0.54 + 0.46 * cos(x / Double(r)))
    }
    let sum = taps.reduce(0, +)
    return taps.map { Float($0 / sum) }
  }

  struct Observation {
    var pitch = 0.0
    var energy = 0.0
    var clarity = 0.0
    var competitor = 0.0
    var balance = 0.0
    var features: [Double] {
      [1, clarity, competitor, balance, abs(pitch - pitch.rounded())]
    }
    // Reproduce with Tests/PitchChecks.swift --train. This score ranks notes for
    // review. It is not a calibrated probability on real vocal recordings.
    static let weights: [Double] = [
      -10.802318716494488, 12.57588858504646, 4.395524986560117,
      0.21436846081764713, 0.07182419220916642,
    ]
    var confidence: Double {
      let value = zip(features, Self.weights).reduce(0.0) { $0 + $1.0 * $1.1 }
      return 1 / (1 + exp(-value))
    }
  }

  /// Cumulative mean normalized difference (YIN) with sub-sample lag interpolation.
  /// One instance per file, with reusable scratch space.
  final class Detector {
    let rate: Double
    let size: Int
    let minLag: Int
    let maxLag: Int
    private var diff: [Double]
    init(rate: Double) {
      self.rate = rate
      minLag = max(2, Int(rate / 1600))
      maxLag = Int(ceil(rate / 62)) + 1
      size = 3 * maxLag
      diff = Array(repeating: 1, count: maxLag + 1)
    }

    func measure(_ x: UnsafePointer<Float>) -> Observation {
      var o = Observation()
      let width = maxLag
      var center: Float = 0
      vDSP_rmsqv(x + width, 1, &center, vDSP_Length(width))
      guard center.isFinite, center > 0.00005 else { return o }
      o.energy = Double(center)
      var sum = 0.0
      for tau in 1...maxLag {
        var d: Float = 0
        let lhs = x + (maxLag - tau) / 2
        vDSP_distancesq(lhs, 1, lhs + tau, 1, &d, vDSP_Length(2 * width))
        sum += Double(d)
        diff[tau] = sum > 1e-12 ? Double(d) * Double(tau) / sum : 1
      }
      var best = minLag
      for lag in minLag..<maxLag {
        if diff[lag] < diff[best] { best = lag }
        if diff[lag] < 0.17, diff[lag] <= diff[lag - 1], diff[lag] <= diff[lag + 1] {
          best = lag
          break
        }
      }
      guard best > minLag, diff[best] < 0.52 else { return o }
      let left = diff[best - 1]
      let middle = diff[best]
      let right = diff[best + 1]
      let curve = left + right - 2 * middle
      let delta = curve > 0 ? min(0.5, max(-0.5, (left - right) / (2 * curve))) : 0
      let freq = rate / (Double(best) + delta)
      o.pitch = 69 + 12 * log2(freq / 440)
      o.clarity = max(0, min(1, 1 - middle))
      if best * 3 / 2 < maxLag {
        let other = diff[(best * 3 / 2)...maxLag].min() ?? middle
        o.competitor = max(0, middle - other)
      }
      var l: Float = 0
      var r: Float = 0
      vDSP_rmsqv(x, 1, &l, vDSP_Length(width))
      vDSP_rmsqv(x + 2 * width, 1, &r, vDSP_Length(width))
      o.balance = Double(min(l, r) / max(0.000001, max(l, r)))
      return o
    }
  }

  private static func segment(_ frames: [Observation], dt: Double, duration: Double) -> [HeardNote]
  {
    let n = frames.count
    guard n >= 4 else { return [] }
    let energy = frames.map(\.energy)
    let sorted = energy.sorted()
    let floor = max(0.00015, sorted[n * 9 / 10] * 0.021)
    let tones = frames.map { f -> Double in
      f.energy >= floor && f.clarity > 0.59 && f.pitch.isFinite ? f.pitch : 0
    }
    // Median filtering and a small hysteresis band suppress vibrato chatter.
    var keys = [Int](repeating: 0, count: n)
    for i in 0..<n {
      let local = tones[max(0, i - 2)...min(n - 1, i + 2)].filter { $0 > 0 }.sorted()
      guard local.count >= 3 else { continue }
      let mid = local[local.count / 2]
      let prev = i > 0 ? keys[i - 1] : 0
      keys[i] = abs(Double(prev) - mid) < 0.72 ? prev : Int(mid.rounded())
    }
    var out = [HeardNote]()
    var a = 0
    while a < n {
      let key = keys[a]
      guard key != 0 else {
        a += 1
        continue
      }
      var b = a + 1
      while b < n && keys[b] == key {
        // A new attack on the same pitch needs a valley after the first attack.
        if b - a >= 8, b + 2 < n {
          let low = min(energy[b - 1], energy[b - 2])
          let before = energy[(b - 7)...(b - 3)].max() ?? 0
          if low < before * 0.44 && energy[b] > low * 1.9 && energy[b + 1] > low * 2.1 {
            break
          }
        }
        b += 1
      }
      let time = Double(a) * dt
      let end = min(duration, Double(b) * dt)
      if end - time >= 0.055 {
        let group = frames[a..<b].filter { abs($0.pitch - Double(key)) < 0.9 }
        let certainty = group.reduce(0.0) { $0 + $1.confidence } / Double(b - a)
        let conf = min(0.99, certainty * min(1, (end - time) / 0.11))
        out.append(HeardNote(key: key, start: time, length: end - time, confidence: conf))
      }
      a = b
    }
    return out
  }

  /// Beat fit uses intervals, so pickup notes and leading silence need no special case.
  private static func estimateTempo(_ notes: [HeardNote]) -> Double {
    guard notes.count >= 3 else { return 100 }
    let gaps = zip(notes.dropFirst(), notes).map { $0.start - $1.start }.filter {
      $0 > 0.07 && $0 < 3
    }
    guard !gaps.isEmpty else { return 100 }
    var bestScore = -Double.infinity
    var chosen = 100.0
    for bpm in 55...186 {
      var score = 0.0
      for gap in gaps {
        let beats = gap * Double(bpm) / 60
        let q = (beats * 4).rounded()
        guard q >= 1 else { continue }
        let weight = q == 4 ? 1.0 : q == 2 || q == 8 ? 0.94 : Int(q) % 2 == 0 ? 0.88 : 0.74
        let error = (beats - q / 4) / max(0.045, beats * 0.065)
        score += weight / (1 + error * error)
      }
      score /= Double(gaps.count)
      score -= 0.032 * abs(log2(Double(bpm) / 105))
      if score > bestScore {
        bestScore = score
        chosen = Double(bpm)
      }
    }
    return chosen
  }

  private static func relativeMajor(_ notes: [HeardNote]) -> Int {
    // Krumhansl-Kessler major and minor pitch-class profiles. The seventh and
    // third are not assumed to be present in a short pentatonic passage.
    let profiles = [
      [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
      [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17],
    ]
    var bins = Array(repeating: 0.0, count: 12)
    for note in notes { bins[note.key % 12] += min(note.length, 1.5) * max(0.25, note.confidence) }
    if let last = notes.last { bins[last.key % 12] += min(0.45, last.length) }
    var highest = -Double.infinity
    var result = 0
    for (mode, profile) in profiles.enumerated() {
      let mean = profile.reduce(0, +) / 12
      let centered = profile.map { $0 - mean }
      let norm = sqrt(centered.reduce(0.0) { $0 + $1 * $1 })
      for root in 0..<12 {
        var fit = 0.0
        for i in 0..<12 { fit += centered[i] * bins[(root + i) % 12] / norm }
        if fit > highest {
          highest = fit
          result = (root + (mode == 0 ? 0 : 3)) % 12
        }
      }
    }
    return result
  }
}
