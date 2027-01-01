import Accelerate
import Foundation

/// Estimates one predominant line in a mix without separating vocal stems.
/// The decoder owns one instance for the selected range, on a background thread.
final class MelodyTracker {
  private struct Candidate {
    var pitch: Float = 0
    var amplitude: Float = 0
    var quality: Float = 0
    var energy: Float = 0
    var prominence: Float = 0
    var aligned: Float = 0
    var coherent: Float = 0
    var brightness: Float = 0
  }
  private struct Node {
    var value: Float = 0
    var from = 0
  }
  private let rate: Double
  let size: Int
  private let fftSize: Int
  private let logSize: vDSP_Length
  private let setup: FFTSetup?
  private var window, real, imag, mid, sidePower: [Float]
  private let low = 40, span = 46, voices = 6
  // Keep six pitch hypotheses per hop. Reuse the FFT and spectral voting buffers.
  private var candidates = [Candidate]()
  private var votes, pitches, central: [Float]
  private let harmonicOffsets = (1...10).map { Float(12 * log2(Double($0))) }
  private let weights: [Float] = [1, 0.88, 0.73, 0.63, 0.57, 0.51, 0.46, 0.43, 0.40, 0.37]

  init(rate inputRate: Double) {
    let rate = inputRate.isFinite && (6000...48000).contains(inputRate) ? inputRate : 12000
    self.rate = rate
    size = max(64, Int(rate * 0.045) * 2)
    logSize = vDSP_Length(ceil(log2(Double(size) * 1.75)))
    fftSize = 1 << Int(logSize)
    setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2))
    window = [Float](repeating: 0, count: size)
    real = [Float](repeating: 0, count: fftSize)
    imag = real
    mid = [Float](repeating: 0, count: fftSize / 2)
    sidePower = mid
    votes = [Float](repeating: 0, count: span * weights.count)
    pitches = votes
    central = votes
    vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
  }

  deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

  private func spectrum(_ x: UnsafePointer<Float>, _ out: inout [Float]) {
    guard let setup else { return }
    let n = vDSP_Length(fftSize)
    vDSP_vclr(&real, 1, n)
    vDSP_vclr(&imag, 1, n)
    vDSP_vmul(x, 1, window, 1, &real, 1, vDSP_Length(size))
    real.withUnsafeMutableBufferPointer { r in
      imag.withUnsafeMutableBufferPointer { i in
        var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        vDSP_fft_zip(setup, &z, 1, logSize, FFTDirection(FFT_FORWARD))
        vDSP_zvmags(&z, 1, &out, 1, n / 2)
      }
    }
  }

  func measure(_ x: UnsafePointer<Float>, side: UnsafePointer<Float>? = nil)
    -> Transcriber.Observation
  {
    let base = candidates.count
    candidates.append(contentsOf: repeatElement(Candidate(), count: voices))
    var obs = Transcriber.Observation()
    var rms: Float = 0
    var center: Float = 0
    vDSP_rmsqv(x, 1, &rms, vDSP_Length(size))
    guard rms.isFinite, rms > 0.00005, setup != nil else { return obs }
    vDSP_rmsqv(x + size * 2 / 5, 1, &center, vDSP_Length(size / 5))
    obs.energy = Double(center)
    spectrum(x, &mid)
    if let side { spectrum(side, &sidePower) }

    // Interpolate resolved Hann peaks, then vote for possible fundamentals. A peak
    // contributes once per candidate and harmonic, even if the FFT is oversampled.
    let binHz = Float(rate / Double(fftSize))
    let scale = 4 / Float(size)
    // A kick or bass note should not set the gate for voice harmonics.
    // Hann energy compensation gives the band RMS in time-domain units.
    let lo = Int(180.0 / binHz)
    let hi = min(mid.count, Int(4300 / binHz))
    var signal: Float = 0
    mid.withUnsafeBufferPointer { buf in
      vDSP_sve(buf.baseAddress! + lo, 1, &signal, vDSP_Length(hi - lo))
    }
    var hasStereo = false
    if side != nil {
      var power: Float = 0
      vDSP_sve(sidePower, 1, &power, vDSP_Length(sidePower.count))
      hasStereo = power > 0.00015 * rms * rms * Float(size * fftSize)
    }
    let fullRMS = rms
    let effective = sqrt(signal * 16 / (3 * Float(size * fftSize)))
    if effective.isFinite { rms = max(0.26 * rms, min(rms, effective)) }
    let gate = rms * 0.023 / scale
    vDSP_vclr(&votes, 1, vDSP_Length(votes.count))
    var strongest: Float = 0
    for i in max(2, Int(75 / binHz))..<min(mid.count - 1, Int(4600 / binHz)) {
      let left = mid[i - 1]
      let m = mid[i]
      let right = mid[i + 1]
      guard m > gate * gate, m >= left, m > right, m.isFinite else { continue }
      let a = log(max(left, 1e-20))
      let b = log(m)
      let c = log(max(right, 1e-20))
      let delta = 0.5 * (a - c) / min(-1e-8, a + c - 2 * b)
      let f = (Float(i) + delta) * binHz
      let midi = 69 + 12 * log2(f / 440)
      guard midi.isFinite else { continue }
      // A centered mono source cancels in L−R. Panned instruments lose
      // weight without discarding an entire stereo channel.
      let position: Float = side == nil ? 1 : 0.10 + 0.90 * m / (m + 2.0 * sidePower[i])
      let presence = min(1, max(0.20, (f - 65) / 150.0))
      let lift = 1 + 0.45 * min(1, max(0, (f - 310) / 830))
      let amplitude = sqrt(m) * scale * position * presence * lift
      guard amplitude.isFinite else { continue }
      strongest = max(strongest, amplitude / lift)
      for h in weights.indices {
        let p = midi - harmonicOffsets[h]
        let k = Int(p.rounded()) - low
        if k < 0 { break }
        if k >= span { continue }
        let j = k * weights.count + h
        let vote = amplitude * weights[h]
        if vote > votes[j] {
          votes[j] = vote
          pitches[j] = p
          let centering: Float = !hasStereo ? 0 : m / (m + 20 * sidePower[i])
          central[j] = sqrt(m) * scale * centering
        }
      }
    }
    // Reject diffuse broadband frames. Tilt toward typical lead registers, but
    // allow lower voices if there is enough coherent harmonic support.
    guard strongest > rms * 0.22 else { return obs }
    for k in 0..<span {
      let j = k * weights.count
      var sum: Float = 0
      var pitch: Float = 0
      var odd: Float = 0
      for h in weights.indices where votes[j + h] > 0 {
        let v = votes[j + h]
        sum += v
        pitch += v * pitches[j + h]
        if h % 2 == 0 { odd += v }
      }
      guard sum > 0, odd >= 0.12 * sum else { continue }
      pitch /= sum
      // Suppress subharmonic ghosts without requiring the fundamental in a
      // voice with resonant higher partials. One strong peak plus a faint
      // unrelated low accompaniment is not evidence of a low octave.
      // Higher partials estimate pitch more precisely. Reject incoherent
      // coincidences that merely share the same rounded semitone.
      let weightedCenter = pitch
      var adjacent: Float = 0
      var upperOdd: Float = 0
      odd = 0
      sum = 0
      pitch = 0
      var last: Float = 0
      for h in weights.indices {
        let delta = abs(pitches[j + h] - weightedCenter)
        let variance = 0.07 + 0.32 / Float(h + 1)
        let a = min(1, variance / max(delta, 1e-5))
        let w = votes[j + h] * a * a
        votes[j + h] = w
        sum += w
        pitch += w * pitches[j + h]
        if h % 2 == 0 {
          odd += w
          if h > 0 { upperOdd += w }
        }
        if h > 1 { adjacent += min(last, w) }
        last = w
      }
      guard sum > 0 && odd > 0.15 * sum else { continue }
      pitch /= sum
      let energy = sum
      let support = [2, 4, 6, 8].reduce(0) { $0 + (votes[j + $1] > 0.024 * sum ? 1 : 0) }
      var fullness: Float = 0
      for h in 1..<7 {
        fullness += min(1, min(votes[j + h], votes[j + h + 1]) / (0.05 * sum))
      }
      fullness = max(0, fullness - 1)
      let oddFraction = odd / sum
      let upper = votes[(j + 2)..<(j + weights.count)].max() ?? 0
      if upper > max(votes[j], votes[j + 1]) && fullness < 2 { sum *= 0.51 }
      sum *= min(1, 0.23 + 1.65 * oddFraction + 0.08 * fullness)
      if votes[j] < sum * 0.08 && fullness < 1.3 { sum *= 0.78 }
      if support < 2 && votes[j + 1] > 0.35 * sum, votes[j + 2] + votes[j + 4] < 0.1 * sum {
        sum *= min(1, 0.38 + 0.34 * votes[j] / votes[j + 1])
      }
      let prior = min(
        1, max(0.24, 1 + (pitch - 55) * 0.070 + min(0.35, max(0, fullness - 1.4) * 0.16)),
        1 - max(0, pitch - 75) * 0.044)
      let coherent = min(1, upperOdd / energy * 4.7) * min(1, adjacent / energy * 3.9)
      var upperWeight: Float = 0
      var upperSupport: Float = 0
      let firstFrequency = exp2((pitch - 69) / 12) * 440
      for h in weights.indices {
        let f = firstFrequency * Float(h + 1)
        let ratio = min(1, max(0, (f - 650) / 800))
        upperWeight += ratio * votes[j + h]
        upperSupport += ratio * min(1, votes[j + h] / (0.032 * energy))
      }
      let voice = min(1, upperWeight / energy * 4) * min(1, upperSupport / 3)
      // Admit a low voice when the central fundamental and several
      // harmonics agree, unless a louder suboctave explains the same peaks.
      let depth = min(1, max(0, (56 - pitch) / 6))

      let core = votes[j] > 0 ? central[j] / rms : 0
      let second = votes[j + 1] > 0 ? central[j + 1] / rms : 0
      let third = votes[j + 2] > 0 ? central[j + 2] / rms : 0
      let fifth = votes[j + 4] > 0 ? central[j + 4] / rms : 0
      let anchor = min(1, max(0, core - 0.15) * 4) * min(1, (second + third + fifth) * 2.7)
      let seventh = votes[j + 6] > 0 ? central[j + 6] / rms : 0
      let stacks = min(1, (third + fifth) * 5 + 0.08) * min(1, (second + adjacent / energy) * 3.2)
      guard firstFrequency.isFinite else { continue }
      let halfBin = min(mid.count - 3, max(2, Int(0.5 * firstFrequency / binHz)))
      let lowPeak = sqrt(mid[(halfBin - 2)...(halfBin + 2)].max() ?? 0) * scale / rms
      let penalty = min(1, max(0, (lowPeak - 0.45) * 2))
      let concentration = min(1, 0.62 + (fifth + seventh) * 8)
      let chest = depth * anchor * stacks * concentration * (1 - penalty * 0.94)
      let lowVoice = prior + chest * 3.0
      let masking = min(1, max(0, (coherent + voice) * 2 + chest))
      let floor = rms + (fullRMS - rms) * (1 - masking)
      let strength =
        (1 + voice * 1.15) * sum * lowVoice * (1 + max(0, fullness - 1.0) * 0.72 + 1.25 * coherent)
        + chest * (core + second + third) * rms * 3.0
      let aligned = min(1, max(0, (oddFraction - 0.14) * 3.8)) * min(1, Float(support) * 0.8)
      guard strength.isFinite, pitch.isFinite, pitch.rounded() >= Float(low),
        pitch.rounded() < Float(low + span)
      else { continue }
      guard strength > floor * 0.13 else { continue }
      var index = base + voices - 1
      if strength <= candidates[index].amplitude { continue }
      while index > base && candidates[index - 1].amplitude < strength {
        candidates[index] = candidates[index - 1]
        index -= 1
      }
      candidates[index] = Candidate(
        pitch: pitch, amplitude: strength,
        quality: min(1, strength / (floor * 1.48)), energy: energy,
        prominence: min(1, energy / (rms * 1.32) + 0.13 * max(0, fullness - 1)),
        aligned: max(coherent, aligned, chest), coherent: max(coherent, chest), brightness: voice)
    }
    let winner = candidates[base]
    obs.pitch = Double(winner.pitch)
    obs.clarity = Double(winner.quality)
    return obs
  }

  func finish(_ frames: [Transcriber.Observation], dt: Double) -> [Transcriber.Observation] {
    let n = frames.count
    guard n > 0, n * voices == candidates.count, dt >= 0.0001, dt <= 1 else { return frames }
    defer { candidates.removeAll() }
    // When the dominant line consistently has a strong upper harmonic stack,
    // weak, dark peaks between its notes tend to come from the backing.
    // Do not require this timbre in sparse, low or ambiguous recordings.
    var tonal = 0
    var bright = 0
    for i in 0..<n {
      let c = candidates[i * voices]
      guard c.amplitude > 0 else { continue }
      tonal += 1
      if c.brightness >= 0.70 && c.quality > 0.97 && c.prominence > 0.85 && c.aligned > 0.65 {
        bright += 1
      }
    }
    if Double(tonal) * dt >= 1 && bright * 4 > tonal * 3 {
      for i in candidates.indices where candidates[i].brightness < 0.35 {
        candidates[i].quality *= 0.24
        candidates[i].amplitude *= 0.24
      }
    }
    let width = voices + 1  // last state = unvoiced
    // Viterbi decoding discourages rapid large jumps while leaving an explicit
    // unvoiced state for pauses, noise and ambiguous transients.
    var path = [Node](repeating: Node(), count: n * width)
    let radius = max(1, Int(1.42 / dt))
    // Track local register and support from odd partials independently
    // of the strongest instant. A quiet fundamental can belong to a voice.
    var sustained = [Float](repeating: 0, count: span)
    var strongestCount = [Int](repeating: 0, count: span)
    var support = [Float](repeating: 0, count: span)
    var oddPower = support
    var region = support
    func slide(_ index: Int, _ sign: Float) {
      guard index >= 0, index < n else { return }
      let peak = candidates[index * voices].amplitude
      guard peak > 0 else { return }
      for j in 0..<voices {
        let c = candidates[index * voices + j]
        if c.amplitude <= 0 { break }
        let k = Int(c.pitch.rounded()) - low
        let w = min(1, c.amplitude / peak) * sign * c.quality
        support[k] += w
        oddPower[k] += w * c.coherent
        for q in max(0, k - 8)...min(span - 1, k + 8) {
          region[q] += w * min(1, Float(9 - abs(q - k)) * 0.22)
        }
        if j == 0 && c.amplitude > 0 { strongestCount[Int(c.pitch.rounded()) - low] += Int(sign) }
        if c.amplitude > 0 { sustained[Int(c.pitch.rounded()) - low] += c.amplitude * sign }
      }
    }
    for i in 0..<min(n, radius) { slide(i, 1) }
    var salience = [Float](repeating: 0, count: voices)
    // Smooth local pitch evidence across attacks and brief masking.
    var recent = [Float](repeating: 0, count: span)
    let margin = max(1, Int(0.06 / dt))
    func slideShort(_ frame: Int, _ sign: Float) {
      guard frame >= 0 && frame < n else { return }
      let strongest = candidates[frame * voices].amplitude
      guard strongest > 0 else { return }
      for j in 0..<voices {
        let c = candidates[frame * voices + j]
        guard c.amplitude > 0 else { break }
        recent[Int(c.pitch.rounded()) - low] += sign * c.amplitude / strongest
      }
    }
    for i in 0..<min(n, margin) { slideShort(i, 1) }
    var result = frames
    let step = Float(dt * 100)
    for i in 0..<n {
      if Task.isCancelled { return frames }
      slideShort(i + margin, 1)
      slideShort(i - margin - 1, -1)
      slide(i + radius, 1)
      slide(i - radius - 1, -1)
      let base = i * voices
      let maximum = max(1, region.max() ?? 1)
      var peak: Float = 1e-8
      for j in 0..<voices {
        let c = candidates[base + j]
        salience[j] = 0
        guard c.amplitude > 0 else { continue }
        let bed = sustained[Int(c.pitch.rounded()) - low] / Float(2 * radius + 1)
        salience[j] = c.amplitude - min(c.amplitude * 0.61, max(0, bed) * 0.32)
        let k = Int(c.pitch.rounded()) - low
        let local =
          max(0, recent[k]) + 0.40
          * (max(0, recent[max(k - 1, 0)]) + max(0, recent[min(span - 1, k + 1)]))
        let consistency = min(1, local / Float(margin * 2 + 1))
        salience[j] *= 1 - 0.6 * (1 - consistency)
        salience[j] *= 1 - 0.85 * max(0, 1 - region[k] / maximum)
        if k >= 12 {
          let oct = max(0, oddPower[k - 12]) / max(0.08 * Float(radius), support[k])
          salience[j] /= 1 + 1.1 * min(1, oct) * (1 - 0.62 * c.coherent)
        }
      }
      // Suppress subharmonics only if the upper voice wins independently
      // nearby and is supported in this frame. Preserve isolated low notes.
      for j in 0..<voices where salience[j] > 0 {
        let c = candidates[base + j]
        for k in 0..<voices where k != j && salience[k] > 0 {
          let upper = candidates[base + k].pitch
          if abs(upper - c.pitch - 12) < 0.7,
            Float(strongestCount[Int(upper.rounded()) - low]) >= 0.035 * Float(2 * radius + 1)
          {
            salience[j] *=
              1 - 0.81
              * (1
                - max(
                  c.aligned,
                  min(
                    1,
                    max(0, oddPower[Int(c.pitch.rounded()) - low])
                      / max(1, support[Int(c.pitch.rounded()) - low]) * 2)))
              * min(1, salience[k] / (salience[j] * 0.45))
          }
        }
        peak = max(peak, salience[j])
      }
      for j in 0..<width {
        let rest = j == voices
        let c = rest ? Candidate() : candidates[base + j]
        var best = Node(value: i == 0 ? 0 : -.infinity)
        if !rest && c.amplitude == 0 {
          path[i * width + j].value = -.infinity
          continue
        }
        if i > 0 {
          for k in 0..<width {
            let cost: Float
            if rest || k == voices {
              cost = j == k ? 0 : 3.9
            } else {
              let dist = abs(c.pitch - candidates[base - voices + k].pitch)
              cost = dist < 0.78 ? dist * 0.16 : 3.2 + min(8.0, dist * 0.67)
            }
            let value = path[(i - 1) * width + k].value - cost
            if value > best.value { best = Node(value: value, from: k) }
          }
        }
        if !rest {
          let share = salience[j] / peak
          best.value += step * (share + c.quality * 0.83 - 1.25)
          var rival: Float = 0
          for k in 0..<voices where j != k { rival = max(rival, salience[k]) }
          let gap = max(0, share - rival / peak)
          candidates[base + j].quality = min(
            0.97, 0.47 + 0.27 * c.quality + 0.15 * gap + 0.08 * share)
        }
        path[i * width + j] = best
      }
    }
    var state = voices
    for j in 0..<voices where path[(n - 1) * width + j].value > path[(n - 1) * width + state].value
    { state = j }
    for i in (0..<n).reversed() {
      var o = Transcriber.Observation()
      if state < voices {
        let c = candidates[i * voices + state]
        o.pitch = Double(c.pitch)
        o.clarity = Double(c.quality)
        // Use measured partial strength for attacks, before weighting by register.
        o.energy = Double(c.energy)
        o.balance = 1
        // A review heuristic for this tracker, independent of YIN calibration.
        o.leadConfidence =
          min(0.96, max(0.08, (o.clarity - 0.52) * 2.26))
          * min(1, 0.45 + 0.60 * Double(c.prominence))
      }
      result[i] = o
      state = path[i * width + state].from
    }
    // A short median filter suppresses single-frame variations in peak count.
    if n >= 5 {
      let raw = result.map(\.energy)
      for i in 2..<(n - 2) where raw[i] > 0 {
        let local = raw[(i - 2)...(i + 2)].sorted()
        result[i].energy = local[2]
      }
    }
    // Wide analysis windows blur repeated attacks on the same key. Mark
    // clear local valleys in the selected partials, not in the drum mix.
    let stepBack = max(2, Int((0.095 / dt).rounded()))
    let near = max(1, Int((0.03 / dt).rounded()))
    if n > 2 * stepBack {
      var last = -2 * stepBack
      for i in stepBack..<(n - stepBack) where i - last > stepBack {
        let left = result[i - stepBack]
        let right = result[i + stepBack]
        guard left.pitch > 0, abs(left.pitch - right.pitch) < 0.72 else { continue }
        let low = result[i].energy
        guard low > 0, low < left.energy * 0.66, low < right.energy * 0.51,
          frames[i].energy < 0.81 * frames[i + stepBack].energy,
          low <= (result[(i - near)...(i + near)].map(\.energy).min() ?? 0)
        else { continue }
        let onset = min(i + near, i + stepBack - 1)
        for j in (onset - 2)..<onset { result[j].energy = low * 0.26 }
        last = i
      }
    }
    return result
  }
}
