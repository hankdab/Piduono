import Foundation

/// A single, editable tempo estimate from note onsets, shared by both detectors.
/// The melody alone cannot always disambiguate half time or a changing tempo.
enum MelodyTempo {
  private struct Interval {
    let seconds: Double
    let weight: Double
    let adjacent: Bool
  }

  static func estimate(_ notes: [HeardNote]) -> Double {
    guard notes.count >= 3 else { return 100 }
    // Spread a bounded number of anchors over the whole recording. Vary the
    // position within each block so a repeated bar is not always sampled on beat 1.
    let count = notes.count - 1
    let anchors = min(count, 512)
    let steps = [1, 2, 4, 7, 11]
    var intervals = [Interval]()
    intervals.reserveCapacity(anchors * steps.count)
    var total = 0.0
    for k in 0..<anchors {
      let first = k * count / anchors
      let next = (k + 1) * count / anchors
      let i = first + ((k * 17 + 3) % (next - first))
      let a = notes[i]
      for step in steps where i + step < notes.count {
        let b = notes[i + step]
        let seconds = b.start - a.start
        // Short-range phase comparisons tolerate rubato and ignore long rests.
        guard seconds >= 0.07, seconds < 9,
          a.confidence.isFinite, b.confidence.isFinite
        else { continue }
        let confidence = max(0.1, min(1, min(a.confidence, b.confidence)))
        let weight = step == 1 ? 2 * confidence : confidence
        intervals.append(Interval(seconds: seconds, weight: weight, adjacent: step == 1))
        total += weight
      }
    }
    guard intervals.count >= 2 else { return 100 }

    func score(_ bpm: Double) -> Double {
      let rate = bpm / 60
      // Allow for timing error in seconds (vibrato, slides, decoder hops)
      // as well as a small beat-relative error. Cauchy weights limit outliers.
      let width = 0.012 + 0.028 * rate
      func fit(_ error: Double) -> Double {
        let x = error / width
        return 1 / (1 + x * x)
      }
      var sum = 0.0
      for pair in intervals {
        let beats = pair.seconds * rate
        let eighth = (2 * beats).rounded()
        let residual = abs(beats - 0.5 * eighth)
        var alignment = eighth > 0 ? fit(residual) : 0
        // Give genuine sixteenth-note syncopations partial credit without
        // treating each short accidental onset as a new beat.
        if residual > 0.125 {
          alignment = max(alignment, 0.55 * fit(0.25 - residual))
        }
        if pair.adjacent {
          // A run of evenly spaced notes should prefer its natural pulse.
          let distance = (beats - 1) / 0.175
          alignment += 0.65 / (1 + distance * distance)
        }
        sum += pair.weight * alignment
      }
      // Faster grids match more accidental intervals. Partially subtract the
      // approximate mean fit of random phases over a quarter-beat residual.
      let chance = 4 * width * (atan(0.15 / width) + 0.55 * atan(0.10 / width))
      return sum / total - 0.6 * chance - 0.045 * abs(log2(bpm / 105))
    }

    var bestBPM = 100.0
    var bestScore = -Double.infinity
    func consider(_ bpm: Double) {
      let value = score(bpm)
      if value > bestScore {
        bestScore = value
        bestBPM = bpm
      }
    }
    // Every coarse candidate uses both local and longer intervals, so a
    // spurious onset cannot confine the search to the wrong tempo family.
    for bpm in 50...200 { consider(Double(bpm)) }
    let centre = bestBPM
    for offset in -9...9 where offset != 0 {
      let bpm = centre + Double(offset) / 10
      if bpm >= 50 && bpm <= 200 { consider(bpm) }
    }
    return bestBPM
  }
}

extension MelodyTempo {
  /// Uses the same centred, roughly 90 ms mono frames as MelodyTracker.
  /// Retains only one onset strength per hop and never seeks in the audio.
  struct Detector {
    private var window = [Double]()
    private var previous = SIMD3<Double>.zero
    private var flux = [Double]()

    mutating func append(_ mid: UnsafePointer<Float>, size: Int) {
      guard size >= 16 else { return }
      let half = size * 2 / 9
      if window.count != half * 2 {
        window = (0..<(half * 2)).map { i in
          let w = sin(.pi * Double(i) / Double(half * 2 - 1))
          return w * w * w * w
        }
      }
      let p = mid + size / 2 - half
      // Broadband energy plus first and second differences to let quiet
      // high-frequency attacks contribute alongside kick and bass.
      var power = SIMD3<Double>.zero
      var a = Double(p[-2]), b = Double(p[-1])
      for i in window.indices {
        let c = Double(p[i])
        let v = SIMD3(c, c - b, c - 2 * b + a)
        power += v * v * window[i]
        a = b
        b = c
      }
      var onset = 0.0
      for band in 0..<3 {
        let value = log(0.005 + sqrt(power[band] / Double(window.count)))
        if value.isFinite {
          onset += min(1.5, max(0, value - previous[band]))
          previous[band] = value
        }
      }
      flux.append(onset)
    }

    /// Phase is a pulse in the first period of this selection, not a bar downbeat.
    func grid(dt: Double, notes: [HeardNote]) -> (bpm: Double, phase: Double)? {
      guard (0.005...0.02).contains(dt), Double(flux.count) * dt >= 5 else { return nil }
      let mean = flux.reduce(0, +) / Double(flux.count)
      guard mean > 0.001 else { return nil }
      let centered = flux.map { $0 - mean }
      let power = centered.reduce(0.0) { $0 + $1 * $1 }
      guard power > 0.001 else { return nil }
      // Score repeated periods, not just the strongest subdivision. Use
      // linear interpolation to account for non-integral samples per beat.
      let limit = min(flux.count / 2, Int(6 * 60 / (50 * dt)) + 2)
      var ac = [Double](repeating: 0, count: limit)
      for lag in Int(0.29 / dt)..<limit {
        if Task.isCancelled { return nil }
        var sum = 0.0
        for i in lag..<centered.count { sum += centered[i] * centered[i - lag] }
        ac[lag] = sum / power
      }
      var best = 0.0, bestTick = 0
      var scores = [Double](repeating: 0, count: 2001)
      for tick in 500...2000 {
        let period = 600 / (Double(tick) * dt)
        var score = 0.0, count = 0
        for multiple in 1...6 {
          let lag = period * Double(multiple)
          let i = Int(lag)
          if i + 1 >= limit { break }
          score += ac[i] + (ac[i + 1] - ac[i]) * (lag - Double(i))
          count += 1
        }
        guard count >= 3 else { continue }
        score /= Double(count)
        scores[tick] = score
        if score > best {
          best = score
          bestTick = tick
        }
      }
      guard best >= 0.12 else { return nil }
      // Alternating accents can make a long loop favour every second beat.
      // Break only close ties, and only when most melodic attacks independently
      // mark the faster pulse. Keep the slow grid for sparse or irregular leads.
      if bestTick <= 1000, notes.count >= 24, scores[2 * bestTick] >= best * 0.93 {
        let fastPeriod = 300 / Double(bestTick)
        var aligned = 0
        for (a, b) in zip(notes, notes.dropFirst()) {
          if abs(b.start - a.start - fastPeriod) < fastPeriod * 0.12 { aligned += 1 }
        }
        if Double(aligned) >= 0.6 * Double(notes.count - 1) {
          bestTick *= 2
        }
      }
      let tempo = Double(bestTick) / 10

      // Refine across the entire clip. Even a small period error would
      // otherwise accumulate into a displaced grid on a long recording.
      let bins = 64
      func fold(_ bpm: Double) -> (strength: Double, phase: Double) {
        var histogram = [Double](repeating: 0, count: bins)
        let scale = dt * bpm / 60 * Double(bins)
        for i in flux.indices {
          let pos = Double(i) * scale
          let j = Int(pos) % bins
          let f = pos - floor(pos)
          histogram[j] += flux[i] * (1 - f)
          histogram[(j + 1) % bins] += flux[i] * f
        }
        var peak = 0.0, index = 0
        for i in histogram.indices {
          var value = 0.0
          for k in -3...3 { value += Double(4 - abs(k)) * histogram[(i + bins + k) % bins] }
          if value > peak { peak = value; index = i }
        }
        let strength = peak * Double(bins) / (16 * mean * Double(flux.count))
        return (strength, Double(index) * 60 / (Double(bins) * bpm))
      }
      let integer = tempo.rounded()
      let regularPulse = fold(integer)
      var bpm = integer
      var pulse = regularPulse
      let resolution = max(0.005, min(0.05, 2 / (dt * Double(flux.count))))
      let span = Int(ceil(0.8 / resolution))
      for k in -span...span {
        if Task.isCancelled { return nil }
        let candidate = tempo + Double(k) * resolution
        guard (50...200).contains(candidate) else { continue }
        let test = fold(candidate)
        if test.strength > pulse.strength {
          bpm = candidate
          pulse = test
        }
      }
      guard pulse.strength > 1.55 else { return nil }
      // A short selection can place the maximum between two phase bins.
      // Prefer a whole BPM only if its folded pulse is nearly as strong.
      if regularPulse.strength > 1.55, pulse.strength <= regularPulse.strength * 1.04 {
        return (integer, regularPulse.phase)
      }
      return (bpm, pulse.phase)
    }
  }
}
