import Foundation

/// Deterministic model checks. No recording, audio device or network is needed.
@main
struct MelodyEditChecks {
  static func check(_ ok: Bool, _ message: String, line: Int = #line) {
    guard !ok else { return }
    FileHandle.standardError.write(Data("Melody edit check failed at line \(line): \(message)\n".utf8))
    exit(1)
  }

  static func note(_ key: Int, _ start: Double, _ length: Double, _ confidence: Double = 0.95)
    -> HeardNote
  {
    HeardNote(key: key, start: start, length: length, confidence: confidence)
  }

  static func main() throws {
    let eof = NSError(domain: NSOSStatusErrorDomain, code: -39)
    let other = NSError(domain: NSOSStatusErrorDomain, code: -50)
    check(Transcriber.isEndPadding(eof, offset: 99_440, length: 100_000, rate: 44100),
          "short packet remainder after decoded audio")
    check(!Transcriber.isEndPadding(eof, offset: 81_000, length: 100_000, rate: 44100),
          "unexpected EOF midstream")
    check(!Transcriber.isEndPadding(other, offset: 99_440, length: 100_000, rate: 44100),
          "never hide other errors")
    try savedSongs()
    editHistory()
    alignmentAndCollisions()
    practiceGrid()
    compactPractice()
    longDraft()
    print("PASS melody editing, flags, undo/redo, downbeats, practice density and legacy songs")
  }

  static func savedSongs() throws {
    // A pre-editing-model fixture, including a note without an audio source.
    let fixture = """
      [{"id":"00000000-0000-4000-8000-000000000001","title":"旧谱","tonic":2,"bpm":96,
        "beatsPerBar":4,"shift":0,"notes":[
          {"key":62,"beat":0,"length":1,"uncertain":false},
          {"key":66,"beat":1.5,"length":0.5,"uncertain":true,"source":17.25}]}]
      """
    let decoder = JSONDecoder()
    let old = try decoder.decode([Song].self, from: Data(fixture.utf8))[0]
    check(old.base == 62 && old.notes[0].source == nil, "old pitch register and optional source")
    check(old.notes[1].uncertain && old.notes[1].source == 17.25, "review and audio offset")
    let encoded = try JSONEncoder().encode([old, old.practiceVersion(.easy)])
    let roundTrip = try decoder.decode([Song].self, from: encoded)
    check(roundTrip[0].id == old.id && roundTrip[0].notes == old.notes, "saved detailed score")
    check(roundTrip[1].id != old.id && roundTrip[1].tonic == old.tonic, "independent practice copy")
  }

  static func editHistory() {
    let source = [note(60, 0, 0.5, 0.51), note(62, 0.75, 0.5),
                  note(64, 1.5, 0.5, 0.36), note(65, 2, 0.25)]
    var edit = MelodyEdit(notes: source, span: 2.5)
    check(edit.flagged == [0, 2] && !edit.hasEdits, "initial flags")
    edit.nextFlag()
    edit.align()
    check(edit.selected == 2 && edit.downbeat == 2, "select and align flagged note")
    edit.nextFlag()
    check(edit.selected == 0, "review wraps")
    edit.usePitch(61)
    check(edit.flagged == [2] && edit.rows[0].original.key == 60, "pitch confirmation")
    edit.revertPitch()
    check(edit.focus?.key == 60 && edit.flagged == [0, 2], "reset restores uncertainty")
    edit.undo()
    edit.split()
    check(!edit.canRedo && edit.selected == 1 && edit.downbeat == 3, "split branches history")
    check(edit.rows.count == 5 && edit.focus?.start == 0.25 && edit.focus?.length == 0.25,
          "split preserves time")
    check(edit.flagged == [1, 3] && edit.rows[0].checked, "new half needs review")
    edit.remove()
    check(edit.downbeat == 2 && edit.flagged == [2], "delete shifts markers")
    edit.undo()
    check(edit.flagged == [1, 3] && edit.downbeat == 3, "undo restores markers")
    edit.redo()
    check(edit.rows.count == 4 && edit.downbeat == 2, "redo restores deletion")
    edit.select(0)
    edit.joinNext()
    check(edit.focus?.length == 1.25 && edit.downbeat == 1 && edit.flagged == [1],
          "merge spans gap and preserves unrelated flag")
    edit.resize(10)
    check(edit.focus?.length == 1.5, "length cannot overlap next attack")
    edit.select(2)
    edit.resize(10)
    check(edit.focus?.length == 0.5, "length cannot extend past the selection")
    while edit.canUndo { edit.undo() }
    check(edit.rows.map(\.note.key) == source.map(\.key) && edit.flagged == [0, 2],
          "undo entire edit sequence")
    check(edit.downbeat == 0 && edit.rows[0].note.length == 0.5, "restore original grid")
    var last = MelodyEdit(notes: [note(60, 0, 0.1)], span: 1)
    last.remove()
    last.joinNext()
    last.split()
    last.usePitch(101)
    last.resize(.nan)
    check(last.rows.count == 1 && !last.canUndo, "invalid edits leave no history")
  }

  static func alignmentAndCollisions() {
    var edit = MelodyEdit(notes: [note(60, 0.25, 0.25), note(62, 0.75, 0.25),
                                  note(64, 1, 0.5), note(67, 2, 0.25, 0.3)], span: 3)
    edit.select(2)
    edit.align()
    for meter in [3, 4] {
      let song = edit.arrange(name: "  拾音  ", bpm: 120, tonic: 2, simple: false,
                              start: 11, meter: meter)
      let bar = Double(meter)
      check(song.notes.map(\.beat) == [bar - 1.5, bar - 0.5, bar, bar + 2], "pickup alignment")
      check(song.notes.map(\.source) == [11.25, 11.75, 12, 13], "absolute audio offsets")
      check(song.beatsPerBar == meter && song.title == "拾音", "meter and title")
      check(song.notes.last?.uncertain == true && song.notes[2].length == 1, "rest preserved")
    }

    var collision = MelodyEdit(notes: [note(60, 0, 0.25), note(40, 1, 0.05, 0.4),
                                      note(64, 1.06, 0.6)], span: 2)
    func keysInDraft(_ value: MelodyEdit) -> [Int] {
      value.arrange(name: "", bpm: 60, tonic: 0, simple: false, start: 0, meter: 4).notes.map(\.key)
    }
    check(keysInDraft(collision) == [60, 64], "stronger note wins the shared slot")
    collision.select(1)
    collision.usePitch(62)
    check(keysInDraft(collision) == [60, 62], "manual confirmation has priority")
    collision.undo()
    collision.align()
    check(keysInDraft(collision) == [60, 40], "downbeat has priority")
  }

  static func practiceGrid() {
    let score = Song(title: "重音和重复音", tonic: 0, bpm: 90, notes: [
      Note(key: 60, beat: 0, length: 0.5), Note(key: 61, beat: 0.5, length: 0.5),
      Note(key: 60, beat: 1, length: 0.5), Note(key: 62, beat: 1.5, length: 0.5),
      Note(key: 65, beat: 4, length: 0.25), Note(key: 67, beat: 4.25, length: 0.75),
    ])
    let easy = score.practiceVersion(.easy)
    check(easy.notes.map(\.beat) == [0, 0.5, 1, 1.5, 4.25], "preserve offbeats, rest and stronger attack")
    check(easy.notes.map(\.key) == [60, 61, 60, 62, 67], "preserve chromatic and repeated keys")
    check(score.practiceVersion(.regular).notes == score.notes, "clean sixteenths stay in place")
    let mixed = Song(title: "弱低音与同音", tonic: 0, bpm: 140, notes: [
      Note(key: 62, beat: 0, length: 1), Note(key: 45, beat: 1, length: 0.75, uncertain: true),
      Note(key: 61, beat: 1.75, length: 1), Note(key: 61, beat: 2.75, length: 0.5, uncertain: true),
      Note(key: 65, beat: 3.25, length: 0.5, uncertain: true), Note(key: 63, beat: 3.75, length: 1),
    ])
    check(mixed.practiceVersion(.easy).notes.map(\.beat) == [0, 1.75, 2.75, 3.75],
          "skip weak intrusions but retain repeated syllables")
    check(mixed.practiceVersion(.regular).notes == mixed.notes, "retain weak attacks for review")
    var phrases = Song(title: "乐句对照", tonic: 0, bpm: 60, notes: [])
    phrases.sourceBeatZero = 0
    phrases.notes = [48, 60, 48, 60, 48, 60, 60, 62, 64, 65, 67, 69].enumerated().map { i, k in
      Note(key: k, beat: Double(i + (i < 6 ? 0 : 8)), length: 0.9)
    }
    let suggestedStart = phrases.comparisonStart(start: 0, end: 24, span: 6)
    check(abs(suggestedStart - 13.76) < 0.001, "choose a varied phrase over octave flicker")
    let raw = [note(48, 1, 0.5), note(60, 1.75, 0.25), note(62, 2.25, 0.5),
               note(60, 2.75, 0.25), note(60, 3, 0.25)]
    let edit = MelodyEdit(notes: raw, span: 4, phase: 0)
    let d = edit.arrange(name: "对照", bpm: 120, tonic: 0, simple: false, start: 10, meter: 4)
    let song = d.practiceVersion(.easy)
    check(song.notes == d.notes && song.sourceBeatZero == 11, "keep exact pitches and origin")
    check(song.soundingNote(at: 10.99) == nil && song.soundingNote(at: 11.10) == 0,
          "lead-in and first attack")
    check(song.soundingNote(at: 11.6) == nil && song.soundingNote(at: 12.1) == nil,
          "do not highlight rests")
    let excerpt = song.comparisonNotes(from: 10, until: 12.1)
    check(excerpt.map(\.beat) == [2, 3.5], "both tracks include the same 1 s lead-in")
    let cut = song.comparisonNotes(from: 11.125, until: 11.25)
    check(cut.count == 1 && cut[0].beat == 0 && cut[0].length == 0.25, "clip a held note at both ends")
    check(song.comparisonNotes(from: 11.5, until: 11.75).isEmpty, "rest before an exact boundary")
    let beyond = song.comparisonNotes(from: 14, until: 15)
    check(beyond.isEmpty, "no stale sound after tail")
  }

  static func compactPractice() {
    var edit = MelodyEdit(notes: [note(60, 0.37, 0.25), note(62, 0.62, 0.25),
                                  note(64, 1.12, 0.5)], span: 2, phase: 0.12)
    func arranged() -> Song {
      edit.arrange(name: "弱起", bpm: 120, tonic: 0, simple: false, start: 0, meter: 4)
    }
    check(arranged().notes.map(\.beat) == [0.5, 1, 2], "grid phase preserves pickup")
    edit.align()
    check(arranged().notes.first?.beat == 0, "manual bar anchor overrides automatic pulse")
    edit.undo()
    check(arranged().notes.first?.beat == 0.5, "undo restores automatic pulse")
    let events = (0..<48).map { i in
      Note(key: i.isMultiple(of: 2) ? 58 : 70, beat: Double(i), length: 1)
    }
    for meter in [2, 3, 4] {
      let original = Song(title: "八度", tonic: 0, bpm: 140, notes: events, beatsPerBar: meter)
      let sparse = original.practiceVersion(.sparse)
      let stride = meter == 3 ? 3 : 2
      check(sparse.notes.count == 48 / stride && sparse.isEasy, "sparse action count")
      check(sparse.notes.enumerated().allSatisfy { i, n in
        n.beat == Double(i * stride) && n.key % 12 == 10 && n.length == 1
      }, "sparse grid fits the meter")
      let easy = original.practiceVersion(.easy)
      check(easy.notes == original.notes, "wide melodic intervals must not collapse to one pitch")
    }
  }

  static func longDraft() {
    let pitches = [37, 54, 61, 70, 85, 96, 72, 65]
    let source = (0..<1024).map { i in
      note(pitches[(i / 4) % pitches.count], Double(i) / 8, 0.125)
    }
    let edit = MelodyEdit(notes: source, span: 128)
    let detail = edit.arrange(name: "长曲", bpm: 120, tonic: 0, simple: false, start: 8, meter: 4)
    let before = detail.notes
    check(before.count == 1024 && detail.practiceVersion(.detail).id == detail.id,
          "all detailed attacks retained")
    check(fitKeys(before.map(\.key), 10) == nil, "source spans several octaves")
    for (level, limit) in [(PracticeDensity.easy, 2), (.regular, 4)] {
      let copy = detail.practiceVersion(level)
      check(copy.notes.count == 256 * limit && copy.bars == detail.bars, "density and duration")
      check(copy.id != detail.id && copy.bpm == detail.bpm, "copy identity and tempo")
      for (i, event) in copy.notes.enumerated() {
        check(event.beat == Double(i) / Double(limit), "no displaced attack")
        check(event.length > 0 && event.length <= 1 / Double(limit), "no overlapping notes")
        guard let time = event.source else { check(false, "missing source position"); return }
        let original = source[Int((time - 8) * 8)]
        check(event.key == original.key, "never transpose an individual note")
      }
    }
    check(detail.notes == before && detail.title == "长曲" && !edit.hasEdits, "original unchanged")
  }
}
