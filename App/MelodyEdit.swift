import Foundation

/// Raw positions stay in seconds relative to the selection. Editing the score
/// never moves the underlying audio or renumbers an unrelated review flag.
struct MelodyEdit {
  struct Entry {
    var note: HeardNote
    var original: HeardNote
    var checked = false
    var flagged: Bool { !checked && note.confidence < 0.70 }
  }
  private struct Revision {
    var rows: [Entry]
    var selected: Int
    var downbeat = 0
  }
  private var current: Revision
  private var history = [Revision]()
  private var redoStack = [Revision]()
  private let phase: Double?
  let span: Double
  var rows: [Entry] { current.rows }
  var selected: Int { current.selected }
  var downbeat: Int { current.downbeat }
  var canUndo: Bool { !history.isEmpty }
  var canRedo: Bool { !redoStack.isEmpty }
  var hasEdits: Bool { canUndo }
  var flagged: [Int] { rows.indices.filter { rows[$0].flagged } }
  var focus: HeardNote? { rows.indices.contains(selected) ? rows[selected].note : nil }

  init(notes: [HeardNote] = [], span: Double = 0, phase: Double? = nil) {
    self.phase = phase
    self.span = max(0, span)
    current = Revision(rows: notes.map { Entry(note: $0, original: $0) }, selected: 0,
                       downbeat: phase == nil ? 0 : -1)
  }

  mutating func select(_ i: Int) {
    guard rows.indices.contains(i) else { return }
    current.selected = i
  }
  mutating func nextFlag() {
    let flags = flagged
    if let i = flags.first(where: { $0 > selected }) ?? flags.first { select(i) }
  }
  private mutating func mark() {
    if history.count >= 25 { history.removeFirst() }
    history.append(current)
    redoStack.removeAll()
  }
  mutating func undo() {
    guard let previous = history.popLast() else { return }
    redoStack.append(current)
    current = previous
  }
  mutating func redo() {
    guard let next = redoStack.popLast() else { return }
    history.append(current)
    current = next
  }
  mutating func usePitch(_ key: Int) {
    guard focus != nil, (24...100).contains(key) else { return }
    let i = selected
    mark()
    current.rows[i].note.key = key
    current.rows[i].checked = true
  }
  mutating func revertPitch() {
    guard focus != nil else { return }
    let i = selected
    let original = rows[i].original
    mark()
    current.rows[i].note.key = original.key
    current.rows[i].note.confidence = original.confidence
    current.rows[i].checked = false
  }
  mutating func align() {
    guard focus != nil, selected != downbeat else { return }
    mark()
    current.downbeat = current.selected
  }
  var maxLength: Double {
    guard let n = focus else { return 0 }
    return max(0, (selected + 1 < rows.count ? rows[selected + 1].note.start : span) - n.start)
  }
  mutating func resize(_ seconds: Double) {
    guard let n = focus, seconds.isFinite, maxLength > 0 else { return }
    let i = selected
    let length = min(maxLength, max(0.04, seconds))
    guard abs(n.length - length) > 0.0001 else { return }
    mark()
    current.rows[i].note.length = length
  }
  mutating func remove() {
    guard rows.count > 1 else { return }
    let i = selected
    mark()
    current.rows.remove(at: i)
    if i < downbeat { current.downbeat -= 1 }
    current.downbeat = min(downbeat, rows.count - 1)
    current.selected = min(i, rows.count - 1)
  }
  mutating func joinNext() {
    guard let n = focus, selected + 1 < rows.count else { return }
    let i = selected
    let next = rows[i + 1].note
    mark()
    current.rows[i].note.length = min(span, next.start + next.length) - n.start
    current.rows.remove(at: i + 1)
    if i < downbeat { current.downbeat -= 1 }
  }
  mutating func split() {
    guard var n = focus, n.length >= 0.15 else { return }
    let i = selected
    mark()
    n.length *= 0.5
    current.rows[i].note.length = n.length
    n.start += n.length
    n.confidence = min(0.60, n.confidence)
    current.rows.insert(Entry(note: n, original: n), at: i + 1)
    if i < downbeat { current.downbeat += 1 }
    current.selected = i + 1
  }

  /// Resolve very short notes that quantize to one slot by duration and clarity.
  /// If simplified, the caller saves the detailed version alongside this one.
  func arrange(
    name: String, bpm: Double, tonic: Int, simple: Bool, start: Double,
    meter: Int
  ) -> Song {
    let grid = simple ? 2.0 : 4.0
    let scale = bpm / 60
    let first = rows.first?.note.start ?? 0
    let anchor: Double
    if rows.indices.contains(downbeat) {
      anchor = rows[downbeat].note.start
    } else if let phase, phase.isFinite, scale > 0 {
      // Automatic phase is a pulse, not an inferred bar accent. Keep a pickup
      // before the first whole beat, allowing for a few milliseconds of jitter.
      anchor = phase + floor((first - phase) * scale + 0.125) / scale
    } else {
      anchor = first
    }
    let pickup = ((anchor - first) * scale * grid).rounded() / grid
    let beatsBefore = ceil(pickup / Double(meter)) * Double(meter)
    var sequence = [Note]()
    var priority = 0.0
    for (i, row) in rows.enumerated() {
      let input = row.note
      let at = max(0, beatsBefore + ((input.start - anchor) * scale * grid).rounded() / grid)
      let length = max(1 / grid, (input.length * scale * grid).rounded() / grid)
      let strength =
        (row.checked || i == downbeat) ? 1000 : min(10, input.length) * (0.35 + input.confidence)
      let event = Note(
        key: input.key, beat: at, length: length,
        uncertain: row.flagged, source: start + input.start)
      if let previous = sequence.last {
        if previous.beat == at {
          if priority < strength {
            sequence[sequence.count - 1] = event
            priority = strength
          }
          continue
        }
        let gap = at - previous.beat
        // Preserve rests, but avoid tiny holes from the decay of a played note.
        let tight = gap <= 2 && previous.length >= gap * 0.74 && gap - previous.length <= 0.25
        sequence[sequence.count - 1].length = tight ? gap : min(previous.length, gap)
      }
      sequence.append(event)
      priority = strength
    }
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return Song(
      title: (title.isEmpty ? "我的旋律" : title) + (simple ? " · 简化" : ""),
      tonic: tonic, bpm: bpm, notes: sequence, beatsPerBar: meter,
      sourceBeatZero: start + anchor - beatsBefore / scale)
  }
}

/// Score and recording share one clock. A cropped preview must keep initial
/// silence and clips that start in a held note, even if the first attack was
/// removed during simplification.
extension Song {
  func comparisonNotes(from start: Double, until end: Double) -> [Note] {
    guard let zero = sourceBeatZero, end > start else { return [] }
    let scale = bpm / 60
    let lo = (start - zero) * scale, hi = (end - zero) * scale
    let first = max(0, lowerBound(forBeat: lo) - 1)
    let last = lowerBound(forBeat: hi)
    guard first < last else { return [] }
    return notes[first..<last].compactMap { note in
      let left = max(lo, note.beat)
      let right = min(hi, note.beat + note.length * 0.92)
      guard right > left + 1e-6 else { return nil }
      var clipped = note
      clipped.beat = left - lo
      clipped.length = right - left
      return clipped
    }
  }

  func soundingNote(at time: Double) -> Int? {
    guard let zero = sourceBeatZero else { return nil }
    let beat = (time - zero) * bpm / 60
    let i = lowerBound(forBeat: beat + 1e-7) - 1
    return i >= 0 && beat < notes[i].beat + notes[i].length * 0.92 ? i : nil
  }

  /// Find an excerpt with several clear, different pitches. A sustained bass
  /// or metronome must not win just because its pitch is stable.
  func comparisonStart(start: Double, end: Double, span: Double) -> Double {
    guard let zero = sourceBeatZero, end - start > span, span > 0 else { return start }
    let unit = 60 / bpm
    var best = 0.0, position = start, total = 0.0
    var endIndex = 0
    var pitches = [Int: Int]()
    // A stable bass and its octave can both be confident. Prefer a phrase
    // with pitch-class variety and fewer large jumps between registers.
    var leaps = 0.0
    func transition(_ i: Int) -> Double {
      let distance = abs(notes[i].key - notes[i - 1].key)
      return min(1, max(0, Double(distance - 4) / 8))
    }
    func weight(_ note: Note) -> Double {
      min(0.72, note.length * unit) * (note.uncertain ? 0.18 : 1)
    }
    for (i, n) in notes.enumerated() {
      let left = max(start, zero + n.beat * unit - 0.24)
      if left + span > end { break }
      while endIndex < notes.count, zero + notes[endIndex].beat * unit < left + span {
        let note = notes[endIndex]
        total += weight(note)
        pitches[note.key % 12, default: 0] += 1
        if endIndex > i { leaps += transition(endIndex) }
        endIndex += 1
      }
      let score = total * Double(min(pitches.count, 5)) / 5 / (1 + 0.1 * max(0, leaps))
      if score > best {
        best = score
        position = left
      }
      if i < endIndex {
        total -= weight(n)
        let pitch = n.key % 12
        pitches[pitch, default: 0] -= 1
        if pitches[pitch] == 0 { pitches[pitch] = nil }
        if i + 1 < endIndex { leaps -= transition(i + 1) }
      }
    }
    return position
  }
}
