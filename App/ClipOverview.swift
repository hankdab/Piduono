import AVFoundation
import Accelerate
import SwiftUI

/// A display envelope, independent of the pitch analysis. Run on a cancellable worker.
/// Empty output means a timeline without a waveform is preferable to expensive decoding.
enum ClipWaveform {
  nonisolated static func read(url: URL) throws -> [Float] {
    try Task.checkCancellation()
    guard url.isFileURL else { return [] }
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = file.processingFormat
    let channels = Int(format.channelCount)
    let length = file.length
    guard length > 0, (1...8).contains(channels), (6000...384000).contains(format.sampleRate),
      Double(length) / format.sampleRate <= 1200, length <= 120_000_000 / Int64(channels),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)
    else { return [] }

    let count = Int(length)
    let stride = max(1, (count + 959) / 960)
    let bins = (count + stride - 1) / stride
    var energy = [Float](repeating: 0, count: bins)
    var peaks = energy
    var offset = 0
    // Decode in order, including compressed files without a seek table.
    while offset < count {
      try Task.checkCancellation()
      try Transcriber.readPCM(file, into: buffer, count: min(count - offset, 8192), offset: offset)
      guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { break }
      var i = 0
      while i < Int(buffer.frameLength) {
        let bin = offset / stride
        let n = min(Int(buffer.frameLength) - i, stride - offset % stride)
        for c in 0..<channels {
          var sum: Float = 0
          var peak: Float = 0
          vDSP_svesq(data[c] + i, 1, &sum, vDSP_Length(n))
          vDSP_maxmgv(data[c] + i, 1, &peak, vDSP_Length(n))
          if sum.isFinite { energy[bin] += sum }
          if peak.isFinite { peaks[bin] = max(peaks[bin], peak) }
        }
        i += n
        offset += n
      }
    }
    try Task.checkCancellation()
    guard offset > 0 else { return [] }
    // Per-channel energy preserves out-of-phase stereo and quiet verses.
    for j in peaks.indices {
      let samples = max(1, min(stride, offset - j * stride) * channels)
      let rms = (energy[j] / Float(samples)).squareRoot()
      let value = 0.84 * rms + 0.16 * peaks[j]
      peaks[j] = value.isFinite ? value : 0
    }
    let maximum = max(0.00001, peaks.max() ?? 0)
    return peaks.map { $0 / maximum }
  }
}

private struct WaveSelection {
  let duration: Double
  let lo: Double
  let hi: Double
  let minimum: Double

  init(_ duration: Double, _ start: Double, _ end: Double) {
    let d = duration.isFinite ? max(0, duration) : 0
    let minimum = min(d, 0.101)
    let l = min(max(0, start.isFinite ? start : 0), d - minimum)
    self.duration = d
    self.minimum = minimum
    lo = l
    hi = min(d, max(l + minimum, end.isFinite ? end : d))
  }

  enum Action { case left, right, slide }
  func moved(_ action: Action, by delta: Double) -> (Double, Double) {
    switch action {
    case .left: return (max(0, min(hi - minimum, lo + delta)), hi)
    case .right: return (lo, min(duration, max(lo + minimum, hi + delta)))
    case .slide:
      let shift = min(duration - hi, max(-lo, delta))
      return (max(0, lo + shift), min(duration, hi + shift))
    }
  }
}

private typealias WaveState<Value> = SwiftUI.State<Value>

/// All timestamps are absolute seconds from the start of the file.
struct ClipOverview: View {
  let peaks: [Float]
  let duration: Double
  let start: Double
  let end: Double
  let playhead: Double?
  let onRange: (Double, Double) -> Void

  private struct Drag {
    let initial: WaveSelection
    let action: WaveSelection.Action
  }

  @WaveState private var drag: Drag?
  @GestureState private var dragging = false
  @Environment(\.isEnabled) private var enabled
  private var selection: WaveSelection { WaveSelection(duration, start, end) }
  private let inset: CGFloat = 17

  var body: some View {
    GeometryReader { bounds in
      let width = max(1, bounds.size.width - inset * 2)
      let s = selection
      let scale = width / max(0.000001, s.duration)
      let left = inset + s.lo * scale
      let right = inset + s.hi * scale
      Canvas { context, size in
        let top: CGFloat = 7
        let bottom = size.height - top
        let mid = size.height / 2
        let track = CGRect(x: left, y: top, width: max(1, right - left), height: bottom - top)
        context.fill(Path(track), with: .color(.jade.opacity(0.14)))
        var bars = Path()
        let count = max(1, Int(width / 3))
        let step = width / CGFloat(count)
        for i in 0..<count {
          let a = i * peaks.count / count
          let b = min(peaks.count, max(a + 1, (i + 1) * peaks.count / count))
          let v = peaks[a..<b].max() ?? 0
          let wave = CGFloat(v.isFinite ? min(1, max(0, v)) : 0)
          let h = max(2, wave * max(1, size.height - 28))
          let bar = CGRect(x: inset + (CGFloat(i) + 0.5) * step - 1, y: mid - h / 2, width: 2, height: h)
          bars.addRoundedRect(in: bar, cornerSize: CGSize(width: 1, height: 1))
        }
        context.fill(bars, with: .color(.fog.opacity(0.46)))
        var active = context
        active.clip(to: Path(track))
        active.fill(bars, with: .color(.jade))
        context.stroke(Path(track), with: .color(.jade), lineWidth: 1.5)
        // Grips live outside the range so they stay distinct for very short phrases.
        for x in [left - 7, right + 7] {
          let grip = CGRect(x: x - 7.5, y: top - 1, width: 15, height: bottom - top + 2)
          context.fill(Path(roundedRect: grip, cornerRadius: 5), with: .color(.jade))
          for offset in [-2.0, 2.0] {
            let line = CGRect(x: x + offset - 0.75, y: mid - 8, width: 1.5, height: 16)
            context.fill(Path(line), with: .color(.sea))
          }
        }
        if let p = playhead, p.isFinite, s.duration > 0 {
          let x = inset + min(s.duration, max(0, p)) * scale
          let line = CGRect(x: x - 1, y: 4, width: 2, height: size.height - 8)
          context.fill(Path(line), with: .color(.honey))
          context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: 1, width: 7, height: 7)), with: .color(.honey))
        }
      }
      .background(Color.sea, in: RoundedRectangle(cornerRadius: 10))
      .contentShape(Rectangle())
      .simultaneousGesture(
        DragGesture(minimumDistance: 4)
          .updating($dragging) { _, state, _ in state = true }
          .onChanged { event in
            guard s.duration > 0, abs(event.translation.width) >= abs(event.translation.height) || drag != nil
            else { return }
            let x = event.startLocation.x
            let margin = min(11, (right - left) * 0.24)
            let action: WaveSelection.Action
            if x >= left - 25 && x < left + margin { action = .left }
            else if x > right - margin && x <= right + 25 { action = .right }
            else { action = .slide }
            let current = drag ?? Drag(initial: s, action: action)
            if drag == nil { drag = current }
            send(current.initial.moved(current.action, by: event.translation.width / scale))
          }
          .onEnded { _ in drag = nil }
          .exclusively(before: SpatialTapGesture().onEnded { event in
            guard s.duration > 0 else { return }
            let target = (event.location.x - inset) / scale
            send(s.moved(.slide, by: target - (s.lo + s.hi) / 2))
          })
      )
      .onChange(of: dragging) { _, active in if !active { drag = nil } }
    }
    .frame(height: 88)
    .accessibilityRepresentation {
      VStack {
        adjustment("选段起点", .left, selection.lo)
        adjustment("移动选段", .slide, (selection.lo + selection.hi) / 2)
        adjustment("选段终点", .right, selection.hi)
      }
    }
  }

  private func send(_ range: (Double, Double)) {
    guard enabled, range.0.isFinite, range.1.isFinite, range.1 > range.0,
      range.0 != start || range.1 != end else { return }
    onRange(range.0, range.1)
  }

  private func adjustment(_ label: String, _ action: WaveSelection.Action, _ value: Double) -> some View {
    Text(label)
      .accessibilityValue(String(format: "%.2f 秒", value))
      .accessibilityAdjustableAction { direction in
        let step = min(1, max(0.01, selection.duration / 100))
        switch direction {
        case .increment: send(selection.moved(action, by: step))
        case .decrement: send(selection.moved(action, by: -step))
        @unknown default: break
        }
      }
  }
}
