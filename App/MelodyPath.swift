import Foundation

/// Pick one non-overlapping melody from Basic Pitch frame predictions. The
/// confidence is a ranking score for review, not a calibrated probability.
enum MelodyPath {
  enum Problem: Error { case invalidFrames }

  private static let bins = 88  // Basic Pitch MIDI 21...108
  private static let low = 36
  private static let width = 90 - low + 1  // melody candidates
  private static let offset = low - 21
  private static let minimum = 0.095

  static func decode(times: [Double], notes: [Float], onsets: [Float], vocal: Bool = false) throws -> [HeardNote] {
    try Task.checkCancellation()
    let n = times.count
    // Bound the working set even for malformed model output. Five minutes
    // at the native frame rate take about 26,000 frames.
    guard n <= 65_536, notes.count == n * bins, onsets.count == notes.count else {
      throw Problem.invalidFrames
    }
    var hops = [Double]()
    hops.reserveCapacity(n)
    for i in 0..<n {
      if i % 256 == 0 { try Task.checkCancellation() }
      guard times[i].isFinite, times[i] >= 0 else { throw Problem.invalidFrames }
      if i > 0 {
        let hop = times[i] - times[i - 1]
        guard hop > 0 else { throw Problem.invalidFrames }
        hops.append(hop)
      }
      for j in i * bins..<(i + 1) * bins {
        guard (0...1).contains(notes[j]), (0...1).contains(onsets[j]) else {
          throw Problem.invalidFrames
        }
      }
    }
    guard n > 1 else { return [] }
    hops.sort()
    let dt = 0.5 * (hops[(n - 2) / 2] + hops[(n - 1) / 2])
    guard dt >= 0.0001, dt <= 1 else { throw Problem.invalidFrames }
    let smooth = try average(notes, columns: bins, radius: radius(0.026, dt))
    let analysis = try evidence(smooth, count: n, dt: dt, vocal: vocal)
    let path = try track(smooth, onsets: onsets, analysis: analysis, count: n, dt: dt, vocal: vocal)
    return try events(
      path, times: times + [times[n - 1] + dt], smooth: smooth,
      onsets: onsets, typical: analysis.typical, dt: dt)
  }

  private static func radius(_ seconds: Double, _ dt: Double) -> Int {
    max(1, Int((seconds / dt).rounded(.toNearestOrEven)))
  }

  private static func clamp(_ value: Float) -> Float { min(1, max(0, value)) }

  /// Centered average, shrinking at the recording edges. Rolling sums avoid
  /// keeping a second full-size Double matrix for the prefix sums.
  private static func average(_ data: [Float], columns: Int, radius: Int) throws -> [Float] {
    var result = [Float](repeating: 0, count: data.count)
    var sum = [Double](repeating: 0, count: columns)
    let count = data.count / columns
    var left = 0
    var right = 0
    for i in 0..<count {
      if i % 256 == 0 { try Task.checkCancellation() }
      while right < min(count, i + radius + 1) {
        for k in 0..<columns { sum[k] += Double(data[right * columns + k]) }
        right += 1
      }
      while left < i - radius {
        for k in 0..<columns { sum[k] -= Double(data[left * columns + k]) }
        left += 1
      }
      let divisor = Double(right - left)
      for k in 0..<columns { result[i * columns + k] = Float(sum[k] / divisor) }
    }
    return result
  }

  private struct Evidence {
    var adjusted: [Float]
    var typical: Float
  }

  private static func evidence(_ smooth: [Float], count: Int, dt: Double, vocal: Bool) throws -> Evidence {
    var adjusted = [Float](repeating: 0, count: count * width)
    var delta = [Float](repeating: 0, count: count)
    var peaks = delta
    // Attenuate likely partials of a simultaneous strong lower pitch and
    // measure when the lower singing register dominates an entire phrase.
    for i in 0..<count {
      if i % 256 == 0 { try Task.checkCancellation() }
      var lower: Float = -2
      var upper: Float = -2
      for j in 0..<width {
        let index = i * bins + offset + j
        let p = smooth[index]
        let related = p * 0.85
        var penalty = 0.13 * clamp((smooth[index - 12] - related) * 3)
        if j + offset >= 19 { penalty += 0.08 * clamp((smooth[index - 19] - related) * 3) }
        if j + offset >= 24 { penalty += 0.045 * clamp((smooth[index - 24] - related) * 3) }
        let value = p - penalty - 0.09 * Float(max(0, (vocal ? 44 : 48) - low - j))
        adjusted[i * width + j] = value
        if j + low < 52 {
          lower = max(lower, value)
        } else {
          upper = max(upper, value)
          peaks[i] = max(peaks[i], p)
        }
      }
      delta[i] = lower - upper
    }
    peaks.sort()
    let position = Double(count - 1) * 0.8
    let index = Int(position)
    var typical = peaks[index] + Float(position - Double(index)) * (peaks[index + 1] - peaks[index])
    if vocal { typical = min(typical, 0.7) }
    let lean = try average(delta, columns: 1, radius: radius(4, dt))
    var raw = [Float](repeating: 0, count: adjusted.count)
    for i in 0..<count {
      if i % 256 == 0 { try Task.checkCancellation() }
      let bias: Float = vocal ? 0.006 : 0.03
      let bassBias = bias - (bias + 0.006) * clamp((lean[i] + 0.1) / 0.1)
      for j in 0..<width {
        let key = j + low
        let b = i * width + j
        adjusted[b] -= bassBias * Float(max(0, 57 - key)) + 0.03 * Float(max(0, key - 74))
        raw[b] = max(0, adjusted[b] - 0.22)
      }
    }
    let support = try average(raw, columns: width, radius: radius(1.65, dt))
    let taper = (0..<9).map { Float(9 - $0) / 9 }
    var region = [Float](repeating: 0, count: width)
    let floor = max(0.16, 0.78 * typical - 0.22)
    for i in 0..<count {
      if i % 256 == 0 { try Task.checkCancellation() }
      let base = i * width
      var strongest: Float = 0.03
      for j in 0..<width {
        var sum: Float = 0
        for k in max(0, j - 8)...min(width - 1, j + 8) {
          sum += support[base + k] * taper[abs(j - k)]
        }
        region[j] = sum
        strongest = max(strongest, sum)
      }
      for j in 0..<width {
        adjusted[base + j] -= floor + (vocal ? 0.21 : 0.17) * (1 - region[j] / strongest)
      }
    }
    return Evidence(adjusted: adjusted, typical: typical)
  }

  /// A rolling window over one of the three features. The state is O(keys)
  /// regardless of clip length or window size.
  private struct Window {
    enum Feature { case bed, motion, attack }
    let feature: Feature
    let radius: Int
    var sums = [Double](repeating: 0, count: width)
    var left = 0, right = 0

    mutating func advance(_ i: Int, count: Int, smooth: [Float], onsets: [Float]) {
      while right < min(count, i + radius + 1) {
        slide(right, sign: 1, smooth: smooth, onsets: onsets)
        right += 1
      }
      while left < i - radius {
        slide(left, sign: -1, smooth: smooth, onsets: onsets)
        left += 1
      }
    }

    mutating func slide(_ i: Int, sign: Double, smooth: [Float], onsets: [Float]) {
      for j in 0..<width {
        let index = i * bins + offset + j
        let p = smooth[index]
        let value: Float
        switch feature {
        case .bed: value = max(0, p - 0.14)
        case .motion: value = max(0, p - 0.19)
        case .attack: value = max(0, onsets[index] - 0.43) * clamp((p - 0.13) * 5)
        }
        sums[j] += sign * Double(value)
      }
    }

    subscript(_ j: Int) -> Float { Float(sums[j] / Double(right - left)) }
  }

  /// Viterbi path over pitches and an explicit silence state. Store only
  /// one byte per predecessor, keeping the two rows of scores in memory.
  private static func track(
    _ smooth: [Float], onsets: [Float], analysis: Evidence,
    count: Int, dt: Double, vocal: Bool
  ) throws -> [Int] {
    let states = width + 1
    var cost = [Float](repeating: 0, count: states * states)
    for j in 0..<width {
      for k in 0..<width where k != j {
        let d = abs(k - j)
        let change = Float(1.15 + min(1.6, Double(d) * 0.115))
        cost[j * states + k] = change + (vocal ? 0.55 : 0.4) * Float(min(5, max(0, d - 5)))
      }
      cost[j * states + width] = vocal ? 1.8 : 1.52
      cost[width * states + j] = vocal ? 1.8 : 1.497
    }
    var bed = Window(feature: .bed, radius: radius(1.3, dt))
    var recent = Window(feature: .motion, radius: radius(0.09, dt))
    var longer = Window(feature: .motion, radius: radius(0.8, dt))
    var attack = Window(feature: .attack, radius: radius(0.035, dt))
    let motion = 0.14 * clamp((0.75 - analysis.typical) / 0.18)
    var parent = [UInt8](repeating: 0, count: count * states)
    var prev = [Float](repeating: 0, count: states)
    var next = prev
    for i in 0..<count {
      if i % 128 == 0 { try Task.checkCancellation() }
      bed.advance(i, count: count, smooth: smooth, onsets: onsets)
      recent.advance(i, count: count, smooth: smooth, onsets: onsets)
      longer.advance(i, count: count, smooth: smooth, onsets: onsets)
      attack.advance(i, count: count, smooth: smooth, onsets: onsets)
      for j in 0..<states {
        var best = -Float.infinity
        var from = 0
        for k in 0..<states {
          let value = prev[k] - cost[j * states + k]
          if value > best {
            best = value
            from = k
          }
        }
        parent[i * states + j] = UInt8(from)
        if j < width {
          let novelty = motion * (recent[j] - longer[j])
          let score = analysis.adjusted[i * width + j] + novelty - 0.22 * bed[j] + 0.36 * attack[j]
          best += score * Float(dt / 0.012)
        }
        next[j] = best
      }
      swap(&prev, &next)
    }
    var result = [Int](repeating: 0, count: count)
    var state = 0
    for j in 1..<states where prev[j] > prev[state] { state = j }
    for i in (0..<count).reversed() {
      result[i] = state
      state = Int(parent[i * states + state])
    }
    return result
  }

  /// Same-key syllables need a fresh attack or a dip followed by a rebound.
  /// Pick stronger evidence first when two candidate boundaries compete.
  private static func boundaries(
    _ a: Int, _ b: Int, column: Int, smooth: [Float],
    onsets: [Float], dt: Double
  ) throws -> [Int] {
    let gap = radius(0.13, dt)
    guard b - a >= 2 * gap else { return [a, b] }
    let back = radius(0.092, dt)
    let forward = radius(0.09, dt)
    var peaks = [Int]()
    for u in (a + gap)...(b - gap) {
      let idx = u * bins + column
      let strength = onsets[idx]
      if strength >= 0.66 && strength > onsets[idx - bins] && strength >= onsets[idx + bins] {
        peaks.append(u)
      }
    }
    peaks.sort { onsets[$0 * bins + column] > onsets[$1 * bins + column] }
    var blocked = [Bool](repeating: false, count: b - a)
    var cuts = [a, b]
    for u in peaks where !blocked[u - a] {
      try Task.checkCancellation()
      let strength = onsets[u * bins + column]
      var before: Float = 1
      var after: Float = 0
      for i in (u - back)..<u { before = min(before, smooth[i * bins + column]) }
      for i in u..<(u + forward) { after = max(after, smooth[i * bins + column]) }
      let delta = after - before
      if strength > 0.88 || (strength >= 0.75 && delta > 0.12)
        || (delta > 0.21 && before < 0.22 && after > 0.32)
      {
        cuts.append(u)
        for i in (u - gap + 1)..<(u + gap) { blocked[i - a] = true }
      }
    }
    return cuts.sorted()
  }

  private static func events(
    _ path: [Int], times: [Double], smooth: [Float],
    onsets: [Float], typical: Float, dt: Double
  ) throws -> [HeardNote] {
    var result = [HeardNote]()
    let n = path.count
    var a = 0
    while a < n {
      try Task.checkCancellation()
      let j = path[a]
      var b = a + 1
      while b < n && path[b] == j { b += 1 }
      defer { a = b }
      guard j < width, times[b] - times[a] >= minimum else { continue }
      let column = offset + j
      let cuts = try boundaries(a, b, column: column, smooth: smooth, onsets: onsets, dt: dt)
      for (x, y) in zip(cuts, cuts.dropFirst()) {
        let duration = times[y] - times[x]
        var sum = 0.0
        for i in x..<y { sum += Double(smooth[i * bins + column]) }
        var onset: Float = 0
        for i in max(0, x - radius(0.05, dt))..<min(y, x + radius(0.08, dt)) {
          onset = max(onset, onsets[i * bins + column])
        }
        let confidence = 0.75 * sum / Double(y - x) + 0.25 * Double(onset)
        let start = max(0, x - radius(0.055, dt))
        let end = min(n, x + radius(min(0.110, duration * 0.45), dt) + 1)
        var peak = start
        for i in start..<end where onsets[i * bins + column] > onsets[peak * bins + column] {
          peak = i
        }
        let strength = onsets[peak * bins + column]
        var refined = min(strength > 0.63 ? times[peak] : times[x], times[y] - minimum)
        if let last = result.last { refined = max(refined, last.start + minimum) }
        if times[y] - refined < minimum - 1e-7 { continue }
        if confidence < Double(typical) * 0.95 - 0.215 && strength < 0.80 { continue }
        if let last = result.last {
          result[result.count - 1].length = min(last.length, refined - last.start)
        }
        result.append(
          HeardNote(
            key: low + j, start: refined, length: times[y] - refined,
            confidence: confidence))
      }
    }
    return result
  }
}
