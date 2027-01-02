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
  var beatPhase: Double? = nil
  var vocalPreview: VocalPreview? = nil
}

/// Both paths produce one melody, never a full polyphonic transcription.
enum Transcriber {
  enum Problem: LocalizedError {
    case noAudio, noMelody, separation, noVoice
    var errorDescription: String? {
      switch self {
      case .noAudio: return "无法读取所选音频，请换用可播放的本地音乐文件。"
      case .noMelody: return "没有找到稳定的旋律。请试试人声更清楚的片段，或切换识别方式。"
      case .separation: return "人声分离未完成。请缩短选段或关闭人声分离后重试。"
      case .noVoice: return "这个选段没有识别到稳定的歌声。请换到演唱部分，或关闭人声分离识别乐器。"
      }
    }
  }

  enum Source: String, CaseIterable, Sendable {
    case mix = "歌曲 · 有伴奏"
    case solo = "清唱 · 单音"
  }

  /// Some compressed files report packet padding as playable duration. The
  /// decoder returns a short block, then eofErr rather than zero frames.
  /// Only accept EOF close to the physical end, never a midstream failure.
  static func readPCM(
    _ file: AVAudioFile, into buffer: AVAudioPCMBuffer, count: Int, offset: Int
  ) throws {
    buffer.frameLength = 0
    do {
      try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
    } catch let error as NSError where isEndPadding(
      error, offset: offset, length: file.length, rate: file.processingFormat.sampleRate)
    {
      buffer.frameLength = 0
    }
  }

  static func isEndPadding(_ error: NSError, offset: Int, length: Int64, rate: Double) -> Bool {
    let remaining = length - Int64(offset)
    return error.domain == NSOSStatusErrorDomain && error.code == -39 && offset > 0
      && remaining >= 0 && Double(remaining) <= min(4096, rate * 0.1)
  }

  static func analyze(
    url: URL, start: Double, duration: Double, sourceType: Source = .solo,
    enhanceMix: Bool = true, separateVocals: Bool = false,
    progress: (@Sendable (Double) -> Void)? = nil
  ) throws -> PitchDraft {
    try Task.checkCancellation()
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
    let selectionStart = skip
    let wanted = min(Double(source.length) - Double(skip), (duration * rate).rounded(.up))
    guard wanted > 0, wanted < Double(Int.max) else { throw Problem.noAudio }
    var unread = Int(wanted)
    let framesToDecode = Double(skip) + wanted
    var reported = -1
    func report(_ fraction: Double) {
      let percent = Int(fraction * 100)
      if percent > reported {
        progress?(fraction)
        reported = percent
      }
    }
    report(0)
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
      report(0.90 * (1 - Double(unread + skip) / framesToDecode))
    }
    let filter = lowPass(factor: step)
    var mono = [Float]()
    var signal = [Float]()
    var frames = [Observation]()
    var beatDetector = MelodyTempo.Detector()
    let tracker = Detector(rate: hz)
    let melody = sourceType == .mix ? MelodyTracker(rate: hz) : nil
    // Keep the beat detector on the unmodified mix. In vocal mode never
    // substitute an instrumental melody if the singer is silent.
    let vocals = melody != nil && enhanceMix && separateVocals
    let separator: VocalSeparator?
    if vocals {
      guard format.channelCount <= 2,
        let url = Bundle.main.url(forResource: "Stems", withExtension: "mlmodelc"),
        let processor = try? VocalSeparator(rate: rate, modelURL: url)
      else { throw Problem.separation }
      separator = processor
    } else { separator = nil }
    var network: PitchNetwork?
    if melody != nil, enhanceMix, let url = Bundle.main.url(forResource: "NMP", withExtension: "mlmodelc") {
      network = try? PitchNetwork(rate: vocals ? VocalSeparator.rate : rate, url: url, guide: separator?.guide)
    }
    if vocals && network == nil { throw Problem.separation }
    let size = melody?.size ?? tracker.size
    let stereo = !vocals && melody != nil && format.channelCount == 2
    var side = [Float]()
    var sideSignal = [Float]()
    let stride = max(1, Int((hz * 0.010).rounded()))
    let dt = Double(stride) / hz
    let half = size / 2
    signal = [Float](repeating: 0, count: half)
    if stereo { sideSignal = signal }
    var totalRead = 0
    func appendFiltered(_ raw: inout [Float], to samples: inout [Float]) {
      if unread == 0 { raw.append(contentsOf: repeatElement(0, count: filter.count - 1)) }
      if raw.count >= filter.count {
        let count = (raw.count - filter.count) / step + 1
        var reduced = [Float](repeating: 0, count: count)
        vDSP_desamp(raw, step, filter, &reduced, vDSP_Length(count), vDSP_Length(filter.count))
        samples.append(contentsOf: reduced)
        raw.removeFirst(min(raw.count, count * step))
      }
      if unread == 0 { samples.append(contentsOf: repeatElement(0, count: half)) }
    }
    while unread > 0 {
      try Task.checkCancellation()
      try readPCM(source, into: chunk, count: min(unread, batch), offset: selectionStart + totalRead)
      let n = Int(chunk.frameLength)
      if n == 0 {
        guard totalRead > 0 else { throw Problem.noAudio }
        unread = 0
        appendFiltered(&mono, to: &signal)
        if stereo { appendFiltered(&side, to: &sideSignal) }
      } else {
        guard let input = chunk.floatChannelData else { throw Problem.noAudio }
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
        if let active = network {
          do {
            if let separator {
              let left = UnsafeBufferPointer(start: input[0], count: n)
              let right = UnsafeBufferPointer(start: input[Int(format.channelCount)-1], count: n)
              try separator.append(left, right) { try $0.withUnsafeBufferPointer(active.append) }
            } else {
              try mono.withUnsafeBufferPointer {
                try active.append(UnsafeBufferPointer(rebasing: $0[offset..<(offset+n)]))
              }
            }
          } catch {
            try Task.checkCancellation()
            if vocals { throw Problem.separation }
            network = nil
          }
        }
        appendFiltered(&mono, to: &signal)
        if stereo {
          // Match the decimator delay in the centre (L+R)/2 and side (L-R)/2 channels.
          let base = side.count
          side.append(contentsOf: repeatElement(0, count: n))
          side.withUnsafeMutableBufferPointer { out in
            let destination = out.baseAddress! + base
            vDSP_vsub(input[1], 1, input[0], 1, destination, 1, vDSP_Length(n))
            var factor: Float = 0.5
            vDSP_vsmul(destination, 1, &factor, destination, 1, vDSP_Length(n))
          }
          appendFiltered(&side, to: &sideSignal)
        }
      }
      var cursor = 0
      signal.withUnsafeBufferPointer { buf in
        sideSignal.withUnsafeBufferPointer { difference in
          while cursor + size <= buf.count {
            let mid = buf.baseAddress! + cursor
            if let melody {
              let lateral = stereo ? difference.baseAddress! + cursor : nil
              if !vocals { frames.append(melody.measure(mid, side: lateral)) }
              beatDetector.append(mid, size: size)
            } else {
              frames.append(tracker.measure(mid))
            }
            cursor += stride
          }
        }
      }
      signal.removeFirst(cursor)
      if stereo { sideSignal.removeFirst(cursor) }
      report(0.90 * (1 - Double(unread) / framesToDecode))
    }
    try Task.checkCancellation()
    if let separator, let network {
      do {
        try separator.finish { try $0.withUnsafeBufferPointer(network.append) }
      } catch {
        try Task.checkCancellation()
        throw Problem.separation
      }
    } else if let melody {
      guard !frames.isEmpty else { throw Problem.noMelody }
      frames = melody.finish(frames, dt: dt)
      try Task.checkCancellation()
    }
    report(0.95)
    let span = min(duration, Double(totalRead) / rate)
    let raw = segment(frames, dt: dt, duration: span)
    var notes = melody == nil ? raw : cleanLead(raw)
    var usedNetwork = false
    if let network {
      if let line = try? network.finish(duration: span) {
        if !line.isEmpty {
          notes = line
          usedNetwork = true
        }
      } else if vocals {
        try Task.checkCancellation()
        throw Problem.separation
      }
    }
    try Task.checkCancellation()
    if vocals && notes.isEmpty { throw Problem.noVoice }
    guard !notes.isEmpty else { throw Problem.noMelody }
    let grid = melody == nil ? nil : beatDetector.grid(dt: dt, notes: notes)
    try Task.checkCancellation()
    let bpm = grid?.bpm ?? MelodyTempo.estimate(notes)
    var method = melody == nil ? "单音检测" : (stereo ? "立体声主旋律估计" : "单声道主旋律估计")
    if usedNetwork { method = vocals ? "人声分离" : "增强旋律" }
    else if melody != nil && enhanceMix { method += " · 已回退" }
    report(1)
    if grid == nil && notes.count < 3 { method += " · 音符过少，暂用 100 BPM" }
    return PitchDraft(notes: notes, bpm: bpm, tonic: relativeMajor(notes), method: method,
                      beatPhase: grid?.phase, vocalPreview: separator?.preview)
  }

  // Rejoin a sustained note across a brief masked region, not across separate attacks.
  private static func cleanLead(_ raw: [HeardNote]) -> [HeardNote] {
    var result = [HeardNote]()
    for (i, n) in raw.enumerated() {
      // Suppress an isolated weak low-frequency attack surrounded by a much
      // higher phrase. Do not change a sustained bass melody or a confident leap.
      if raw.count >= 6, n.confidence < 0.70, n.length < 0.32 {
        let neighbours = raw[max(0, i - 4)..<min(raw.count, i + 5)].filter {
          $0.start != n.start && abs($0.start - n.start) < 2.8
        }.map(\.key).sorted()
        if neighbours.count >= 3 && neighbours[0] - n.key >= 10
          && neighbours[neighbours.count / 2] - n.key >= 14
        {
          continue
        }
      }
      if n.length < 0.085 && n.confidence < 0.68 { continue }
      // A weak fragment immediately before a stronger attack can be bleed
      // or a transient lock to an overtone. Keep real repeated notes and
      // octave leaps unless the adjoining phrase supports a single onset.
      if let fragment = result.last, fragment.confidence < 0.70,
        n.start - fragment.start - fragment.length < 0.045
      {
        if fragment.key == n.key, fragment.length < 0.17,
          n.length > 2 * fragment.length, n.confidence > fragment.confidence + 0.15
        {
          result.removeLast()
        } else if result.count >= 2, fragment.key == n.key + 12,
          fragment.length < 0.31, n.length > 1.8 * fragment.length,
          n.confidence > fragment.confidence
        {
          let previous = result[result.count - 2]
          if abs(previous.key - n.key) <= 4, abs(previous.key - fragment.key) >= 9,
            fragment.start - previous.start - previous.length < 0.12
          {
            var combined = n
            combined.start = fragment.start
            combined.length = n.start + n.length - fragment.start
            result[result.count - 1] = combined
            continue
          }
        }
      }
      if let last = result.last, last.key == n.key,
        n.start - last.start - last.length < 0.075,
        min(last.length, n.length) < 0.135
      {
        result[result.count - 1].length = n.start + n.length - last.start
        result[result.count - 1].confidence = min(0.76, max(last.confidence, n.confidence))
      } else {
        result.append(n)
      }
    }
    return result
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
    var leadConfidence: Double?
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
      if let leadConfidence { return leadConfidence }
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
          let rebound = low < before * 0.44 && energy[b] > low * 1.9 && energy[b + 1] > low * 2.1
          let freshAttack =
            b - a >= 15 && b + 3 < n && energy[b] > low * 1.55
            && energy[b + 1] > before * 1.95 && energy[b + 2] > before * 1.6
          if rebound || freshAttack {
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
    // Where the melody supplies enough evidence, favour the spelling
    // that accounts for its sustained pitch classes without accidentals.
    // This changes only the notation, never the keyboard or output pitches.
    let duration = bins.reduce(0, +)
    let complete = bins.filter { $0 > 0.015 * duration }.count >= 6
    var highest = -Double.infinity
    var result = 0
    for (mode, profile) in profiles.enumerated() {
      let mean = profile.reduce(0, +) / 12
      let centered = profile.map { $0 - mean }
      let norm = sqrt(centered.reduce(0.0) { $0 + $1 * $1 })
      for root in 0..<12 {
        var fit = 0.0
        for i in 0..<12 { fit += centered[i] * bins[(root + i) % 12] / norm }
        let major = (root + (mode == 0 ? 0 : 3)) % 12
        if complete {
          for offset in [1, 3, 6, 8, 10] {
            fit -= 1.55 * bins[(major + offset) % 12]
          }
        }
        if fit > highest {
          highest = fit
          result = major
        }
      }
    }
    return result
  }
}
