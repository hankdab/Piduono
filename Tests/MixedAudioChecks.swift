import AVFoundation
import Foundation

/// The bundled 20-second exercise is a synthetic stereo mix: a central lead,
/// guitar, bass and drums. The original score is independent of the detector.
@main
enum MixedAudioChecks {
  // (eighth-note offset from the start of the file at 96 BPM, lead MIDI pitch)
  static let score: [(Int, Int)] = [
    (2, 59), (4, 62), (5, 64), (6, 67), (8, 66), (10, 62),
    (12, 59), (13, 62), (14, 64), (16, 64), (18, 62), (20, 60),
    (21, 62), (22, 59), (25, 57), (26, 59), (28, 62), (32, 59),
    (33, 62), (34, 64), (36, 67), (37, 69), (38, 71), (40, 69),
    (43, 67), (44, 66), (46, 62), (48, 64), (50, 64), (51, 62),
    (52, 60), (54, 59), (56, 57), (57, 59), (58, 62), (60, 55),
  ]

  static func check(_ ok: Bool, _ message: String) {
    if !ok {
      FileHandle.standardError.write(Data("Synthetic mix check failed: \(message)\n".utf8))
      exit(1)
    }
  }

  static func main() {
    check(CommandLine.arguments.count == 2, "expected the decoded exercise WAV")
    do {
      for enhanced in [false, true] {
        try verify(URL(fileURLWithPath: CommandLine.arguments[1]), enhanced: enhanced)
      }
    } catch {
      check(false, "audio processing: \(error)")
    }
  }

  static func verify(_ file: URL, enhanced: Bool) throws {
    let pcm = try AVAudioFile(forReading: file)
    check(pcm.length == 960_000 && pcm.processingFormat.channelCount == 2
      && pcm.processingFormat.sampleRate == 48_000, "expected 20 s, 48 kHz, stereo")
    let draft = try Transcriber.analyze(url: file, start: 0, duration: 20, sourceType: .mix, enhanceMix: enhanced)
    check(draft.method.contains("增强旋律") == enhanced, "unexpected analysis path: " + draft.method)
    let notes = draft.notes
    // The ±120 ms windows do not overlap. Align by onset only, never by key
    // or confidence. Unmatched detections (including duplicates) are extras.
    var matched = Set<Int>()
    var wrong = 0
    for (offset, key) in score {
      let start = Double(offset) * 0.3125
      func error(_ i: Int) -> Double { abs(notes[i].start - start) }
      let candidates = notes.indices.filter { !matched.contains($0) && error($0) <= 0.120 + 1e-10 }
      if let best = candidates.min(by: { error($0) < error($1) }) {
        matched.insert(best)
        if notes[best].key != key { wrong += 1 }
      }
    }
    let missed = score.count - matched.count
    let extra = notes.count - matched.count
    let correct = matched.count - wrong
    let flagged = notes.filter { $0.confidence < 0.7 }.count
    print("Synthetic MP3 via FFmpeg: \(correct)/\(score.count), wrong=\(wrong), missed=\(missed), "
      + "extra=\(extra), flagged=\(flagged), BPM=\(draft.bpm)")
    check(correct == score.count && extra == 0, "lead pitch or onset changed")
    check(abs(draft.bpm - 96) <= 2, "tempo")

    let editor = MelodyEdit(notes: notes, span: 20, phase: draft.beatPhase)
    let detail = editor.arrange(name: "伴奏练习", bpm: draft.bpm, tonic: draft.tonic,
                                simple: false, start: 0, meter: 4)
    let easy = detail.practiceVersion(.easy)
    check(detail.notes.map(\.key) == score.map { $0.1 }, "detail lost or reordered notes")
    check(detail.notes.map(\.source) == notes.map { Optional($0.start) }, "source time links")
    check(detail.notes.filter(\.uncertain).count == flagged, "review flags")
    check(easy.isEasy && easy.id != detail.id && easy.bars == 8, "independent eight-bar copy")
    check(easy.notes == detail.notes, "clean eighth notes must survive at the same pitch and beat")
    check(easy.notes.map(\.beat) == score.map { Double($0.0 - score[0].0) / 2 },
          "retain syncopations and repeated syllables")
    for (i, event) in easy.notes.enumerated() {
      let end = i + 1 < easy.notes.count ? easy.notes[i + 1].beat : Double(easy.bars * 4)
      check(event.length > 0 && event.beat + event.length <= end, "overlap at \(i)")
      check(detail.notes.contains { $0.source == event.source && $0.key == event.key },
            "invented pitch class or lost audio link at \(i)")
    }
    print("PASS synthetic mix → \(detail.notes.count) detailed → \(easy.notes.count) beginner notes")
  }
}
