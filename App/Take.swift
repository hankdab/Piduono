import Foundation

struct Take: Codable, Identifiable {
  var id = UUID()
  var title: String
  var events: [PlayEvent]
  var created = Date()
  var report: ResultCard?
  var span: Double { max(0.1, events.last?.time ?? 0) }

  /// Return a self-contained performance. The recorder appends events in time order.
  /// Notes already sounding at the cut restart at zero, with their original timbre.
  /// This is an event edit, not a sample-exact slice of rendered audio.
  func clipped(_ start: Double, _ end: Double, tone: Tone?) -> [PlayEvent] {
    guard start.isFinite, end.isFinite else { return [] }
    let lower = max(0, start)
    let upper = min(end, span)
    guard upper > lower else { return [] }

    var held: [Int: PlayEvent] = [:]
    var pedal: PlayEvent?
    var ringing: [PlayEvent] = []
    var output: [PlayEvent] = []

    func emit(_ note: PlayEvent, _ time: Double, _ down: Bool) {
      output.append(PlayEvent(time: time, key: note.key, down: down, tone: tone ?? note.tone))
    }
    func apply(_ e: PlayEvent, beforeCut: Bool) {
      if e.key == -1 {
        pedal = e.down ? e : nil
        if beforeCut && !e.down { ringing.removeAll(keepingCapacity: true) }
      } else {
        // A retrigger can leave a previous voice ringing under the pedal,
        // including a second occurrence of the same note with a different tone.
        if let previous = held.removeValue(forKey: e.key), beforeCut && pedal != nil {
          ringing.append(previous)
        }
        if e.down { held[e.key] = e }
      }
    }

    var cursor = 0
    if lower > 0 {
      // Include releases at the exact left edge. Rebuilding after those
      // events prevents a spurious attack when a finger or pedal just lifted.
      while cursor < events.count, events[cursor].time <= lower {
        apply(events[cursor], beforeCut: true)
        cursor += 1
      }
      if let pedal { emit(pedal, 0, true) }
      for note in ringing {
        emit(note, 0, true)
        emit(note, 0, false)  // the pedal, not the finger, is holding it
      }
      for note in held.values.sorted(by: { $0.key < $1.key }) { emit(note, 0, true) }
    }

    while cursor < events.count {
      let event = events[cursor]
      if event.time > upper { break }
      cursor += 1
      if event.time == upper {
        // Keep real note-offs and pedal-up in the order they were played.
        guard !event.down,
          event.key == -1 ? pedal != nil : held[event.key] != nil
        else { continue }
      }
      apply(event, beforeCut: false)
      emit(event, event.time - lower, event.down)
    }
    // An attack exactly at the right edge belongs to the following clip.
    // Close existing notes first, then release the pedal once.
    for note in held.values.sorted(by: { $0.key < $1.key }) {
      emit(note, upper - lower, false)
    }
    if let pedal { emit(pedal, upper - lower, false) }
    return output.contains { $0.key >= 0 && $0.down } ? output : []
  }
}
