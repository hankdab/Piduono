import Accelerate
import CoreML
import Foundation

/// Streaming inference for Spotify Basic Pitch (ICASSP 2022). The model
/// detects concurrent notes, not singers. MelodyPath selects one line.
final class PitchNetwork {
  private enum Failure: Error { case shape, probabilities }
  private let model: MLModel
  private let input: MLMultiArray
  private let features: MLDictionaryFeatureProvider
  private static let sampleRate = 22_050.0
  private static let window = 43_844
  private static let trim = 15
  private static let hop = window - 2 * trim * 256
  private let resampler: PitchResampler
  private var buffer = [Float](repeating: 0, count: trim * 256)
  private var windowStart = 0
  private var times = [Double]()
  private var notes = [Float]()
  private var onsets = [Float]()
  private var committed = [HeardNote]()
  private var committedUntil = 0.0

  private let guide: VocalGuide?

  init(rate: Double, url: URL, guide: VocalGuide? = nil) throws {
    self.guide = guide
    resampler = PitchResampler(rate: rate, target: Self.sampleRate)
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    model = try MLModel(contentsOf: url, configuration: config)
    input = try MLMultiArray(shape: [1, NSNumber(value: Self.window), 1], dataType: .float32)
    features = try MLDictionaryFeatureProvider(dictionary: ["input_2": input])
  }

  func append(_ samples: UnsafeBufferPointer<Float>) throws {
    resampler.append(samples, to: &buffer)
    while buffer.count >= Self.window {
      try predict(count: 142)
      buffer.removeFirst(Self.hop)
    }
  }

  func finish(duration: Double) throws -> [HeardNote] {
    try Task.checkCancellation()
    resampler.finish(to: &buffer)
    let end = min(resampler.produced, Int(ceil(duration * Self.sampleRate)))
    while windowStart < end {
      if buffer.count < Self.window {
        buffer.append(contentsOf: repeatElement(0, count: Self.window - buffer.count))
      }
      try predict(count: min(142, (end - windowStart + 255) / 256))
      buffer.removeFirst(Self.hop)
    }
    try decode(final: true)
    return committed.compactMap { note in
      var n = note
      n.length = min(n.length, duration - n.start)
      guard n.length > 0.04 else { return nil }
      // Convert the detector's combined activation into a review rank.
      // Here 0.40 is the review threshold, not a probability of correctness.
      n.confidence = min(1, n.confidence + 0.30)
      return n
    }
  }

  private func predict(count: Int) throws {
    try Task.checkCancellation()
    try autoreleasepool {
      // A long instrumental break can produce an all-zero vocal window.
      // Basic Pitch normalizes by signal level and can return NaNs here.
      // Represent silence explicitly, preserving the shared frame clock.
      if !buffer.prefix(Self.window).contains(where: { abs($0) > 1e-7 }) {
        notes.append(contentsOf: repeatElement(0, count: count * 88))
        onsets.append(contentsOf: repeatElement(0, count: count * 88))
        return
      }
      input.withUnsafeMutableBytes { bytes, strides in
        let destination = bytes.bindMemory(to: Float.self)
        for i in 0..<Self.window { destination[i * strides[1]] = buffer[i] }
      }
      let prediction = try model.prediction(from: features)
      try Self.read(prediction, "Identity_1", count, into: &notes)
      try Self.read(prediction, "Identity_2", count, into: &onsets)
    }
    // Re-anchor each window. The 43,844-sample input isn't an exact
    // multiple of 256; a single global frame clock drifts over a full song.
    for frame in 0..<count {
      let time = Double(windowStart + frame * 256) / Self.sampleRate
      times.append(time)
      guide?.refine(time: time, notes: &notes, offset: notes.count - (count - frame) * 88)
    }
    windowStart += Self.hop
    guide?.discard(before: Double(windowStart) / Self.sampleRate)
    if times.count >= 142 * 180 { try decode(final: false) }
  }

  static func read(
    _ result: MLFeatureProvider, _ name: String, _ count: Int, into data: inout [Float]
  ) throws {
    guard let values = result.featureValue(for: name)?.multiArrayValue,
      values.dataType == .float32, values.shape.map(\.intValue) == [1, 172, 88],
      (1...142).contains(count)
    else { throw Failure.shape }
    let stride = values.strides.map(\.intValue)
    try values.withUnsafeBytes { raw in
      let v = raw.bindMemory(to: Float.self)
      guard stride[1] > 0, stride[2] > 0,
        (trim + count - 1) * stride[1] + 87 * stride[2] < v.count
      else { throw Failure.shape }
      for i in trim..<(trim + count) {
        for j in 0..<88 {
          let x = v[i * stride[1] + j * stride[2]]
          guard x.isFinite else { throw Failure.probabilities }
          data.append(min(1, max(0, x)))
        }
      }
    }
  }

  /// Bound the feature histories even for a long selection. Keep enough
  /// overlapping context for the local register estimate on both sides.
  private func decode(final: Bool) throws {
    guard let last = times.last else { return }
    let cutoff = final ? Double.infinity : last - 8
    let sequence = try MelodyPath.decode(times: times, notes: notes, onsets: onsets, vocal: guide != nil)
    for var n in sequence where n.start + n.length > committedUntil && n.start < cutoff {
      let end = min(n.start + n.length, cutoff)
      n.start = max(n.start, committedUntil)
      n.length = end - n.start
      if let previous = committed.last, n.start == committedUntil,
        abs(previous.start + previous.length - n.start) < 0.0001, previous.key == n.key
      {
        committed[committed.count - 1].length = end - previous.start
      } else if n.length > 0.04 {
        committed.append(n)
      }
    }
    if !final {
      committedUntil = cutoff
      let drop = times.prefix { $0 < cutoff - 8 }.count
      times.removeFirst(drop)
      notes.removeFirst(drop * 88)
      onsets.removeFirst(drop * 88)
    }
  }
}

/// A windowed sinc interpolator with an absolute output clock. Keeps filter
/// history across AVAudioFile blocks, including when the input rate is 48 kHz.
final class PitchResampler {
  private let ratio: Double
  private let radius: Int
  private let taps: [[Float]]
  private var held: [Float]
  private var origin: Int
  private var read = 0
  private(set) var produced = 0

  init(rate: Double, target: Double) {
    let step = rate / target
    ratio = step
    let r = Int(ceil(max(1, step) * 12))
    radius = r
    origin = -r
    held = Array(repeating: 0, count: r)
    let cutoff = 0.94 / max(1, step)
    taps = (0...128).map { phase in
      let kernel: [Double] = (-r...r).map { index in
        let t = Double(index) - Double(phase) / 128
        let sinc = t == 0 ? cutoff : sin(Double.pi * cutoff * t) / (Double.pi * t)
        return sinc * (0.5 + 0.5 * cos(Double.pi * min(1, abs(t) / Double(r))))
      }
      let norm = kernel.reduce(0, +)
      return kernel.map { Float($0 / norm) }
    }
  }

  func append(_ x: UnsafeBufferPointer<Float>, to output: inout [Float]) {
    held.append(contentsOf: x)
    read += x.count
    drain(to: &output)
  }

  func finish(to output: inout [Float]) {
    held.append(contentsOf: repeatElement(0, count: radius))
    drain(to: &output)
  }

  private func drain(to output: inout [Float]) {
    held.withUnsafeBufferPointer { x in
      let upper = min(read, origin + x.count - radius)
      while Double(produced) * ratio < Double(upper) {
        let position = Double(produced) * ratio
        let center = Int(position)
        let phase = Int(((position - Double(center)) * 128).rounded())
        let kernel = taps[phase]
        var value: Float = 0
        vDSP_dotpr(
          x.baseAddress! + (center - radius - origin), 1, kernel, 1, &value,
          vDSP_Length(kernel.count))
        output.append(value)
        produced += 1
      }
    }
    let drop = min(held.count, Int(Double(produced) * ratio) - radius - origin)
    if drop > 0 {
      held.removeFirst(drop)
      origin += drop
    }
  }
}
