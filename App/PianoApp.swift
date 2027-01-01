import AVFoundation
import SwiftUI

typealias UIState<Value> = SwiftUI.State<Value>

@main struct PianoApp: App {
  @StateObject private var studio = Studio()
  var body: some Scene { WindowGroup { Stage(s: studio).preferredColorScheme(.dark).tint(.jade) } }
}

extension View {
  @ViewBuilder func observeFold(_ closure: @escaping (Bool) -> Void) -> some View {
    #if compiler(>=6.3)
      if #available(iOS 27.1, *) {
        self.onHingeChange { old, new in
          if new.hinge?.status != old.hinge?.status { closure(new.hinge?.status == .closed) }
        }
      } else {
        self
      }
    #else
      self
    #endif
  }
}

struct Stage: View {
  @ObservedObject var s: Studio
  @Environment(\.scenePhase) var phase
  @UIState private var folded = false
  var body: some View {
    GeometryReader { g in
      let middle = (g.size.height + g.safeAreaInsets.bottom - g.safeAreaInsets.top) / 2
      let short = g.size.height < 510
      let keyboardFirst = s.swapped && !short && !folded
      let headerHeight =
        short ? g.size.height * 0.45 : keyboardFirst ? g.size.height - middle : middle
      VStack(spacing: 0) {
        if keyboardFirst { keyboard(short).frame(height: middle - 6) }
        if folded { outer } else { music(short).frame(height: max(90, headerHeight - 6)) }
        if !keyboardFirst && !folded { keyboard(short).frame(maxHeight: .infinity) }
      }
      .padding(.horizontal, short ? 10 : 15)
      .onChange(of: g.size.width) { old, new in if abs(old - new) > 40 { s.background() } }
    }
    .background(
      LinearGradient(
        colors: [Color.panel, Color.sea, .black], startPoint: .topLeading, endPoint: .bottomTrailing
      ).ignoresSafeArea()
    )
    .buttonStyle(.plain)
    .sheet(item: $s.sheet, onDismiss: { s.stopReplay() }) { page in
      NavigationStack {
        Group {
          switch page {
          case .songs: SongList(s: s)
          case .settings: PracticeSettings(s: s)
          case .tones: ToneList(s: s)
          case .importFile: TranscriptionView(s: s)
          case .report: ReportView(s: s)
          case .takes: Recordings(s: s)
          }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { s.sheet = nil } } }
        .scrollContentBackground(.hidden).background(Color.sea)
      }.presentationDragIndicator(.visible).tint(.jade)
    }
    .alert(
      "练习提示",
      isPresented: Binding(
        get: { s.info != nil && s.sheet == nil }, set: { if !$0 { s.info = nil } })
    ) {
      Button("好") { s.info = nil }
    } message: {
      Text(s.info ?? "")
    }
    #if DEBUG
      .task {
        if CommandLine.arguments.contains("-DuoProbe") {
          let lines = await DuoProbe.run()
          s.info = lines + "\n" + DuoProbe.exercise()
        }
      }
    #endif
    .observeFold { closed in
      s.background()
      folded = closed
    }
    .onChange(of: phase) { _, new in if new != .active { s.background() } }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      _ in s.background()
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) {
      _ in
      let wireless = Studio.bluetoothNow
      if wireless != s.bluetooth {
        s.background()
        s.bluetooth = wireless
      }
    }
  }
  var outer: some View {
    VStack(spacing: 20) {
      Text("Piduono").font(.title.bold())
      Button(s.demo ? "停止示范" : "听示范 · " + s.song.title) {
        if s.mode == .free { s.setMode(.wait) }
        s.go(demo: true)
      }
      Button("打开曲库") { s.open(.songs) }
      Button("回听演奏") { s.open(.takes) }
      Button("导入与校对") { s.open(.importFile) }
      Button("进入琴键界面") {
        s.pause()
        folded = false
      }
    }.foregroundStyle(Color.jade).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(
        width: 39, height: 39
      ).contentShape(Rectangle())
    }.accessibilityLabel(title)
  }
  func music(_ compact: Bool) -> some View {
    VStack(spacing: compact ? 1 : 8) {
      HStack(spacing: 1) {
        Button {
          s.open(.songs)
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "music.note.list").foregroundStyle(Color.jade)
            Text(s.mode == .free ? "自由弹奏" : s.song.title).font(
              .system(size: compact ? 17 : 21, weight: .semibold, design: .serif)
            ).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(Color.fog)
          }.frame(minHeight: 38)
        }
        Spacer()
        icon("square.and.arrow.down", "导入歌曲") { s.open(.importFile) }
        icon("waveform", "我的演奏") { s.open(.takes) }
        icon("slider.horizontal.3", "练习设置") { s.open(.settings) }
      }
      if !compact {
        Picker("模式", selection: Binding(get: { s.mode }, set: { s.setMode($0) })) {
          ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
      }
      if s.mode == .free {
        HStack {
          icon("chevron.left", "低八度") { s.firstKey = max(0, s.firstKey - 7) }
          Spacer()
          VStack(spacing: 5) {
            Text(nameOf(s.keysVisible.first!) + "   —   " + nameOf(s.keysVisible.last!)).font(
              .title2.monospacedDigit().weight(.medium))
            if !compact {
              Text(s.recording ? "录制中  " + clock(s.renderedSeconds) : "左右切换音区").font(.caption)
                .foregroundStyle(Color.fog)
            }
          }
          Spacer()
          icon("chevron.right", "高八度") {
            s.firstKey = min(naturals.count - s.width, s.firstKey + 7)
          }
        }.disabled(!s.held.isEmpty).frame(maxHeight: .infinity)
      } else {
        if !compact {
          HStack {
            Text(
              s.song.label + "   " + String(s.song.beatsPerBar) + "/4  ·  "
                + String(Int((s.song.bpm * s.speed).rounded())) + " BPM")
            if s.song.shift != 0 { Text("已移调").foregroundStyle(Color.honey) }
            Spacer()
            Text("第 \(s.visibleBar + 1) / \(s.song.bars) 小节")
          }.font(.subheadline.monospacedDigit()).foregroundStyle(Color.fog).padding(.top, 4)
        }
        NumberedScore(s: s).frame(maxHeight: .infinity)
        if !compact {
          ProgressView(value: min(1, max(0, (s.beat - s.offset) / max(1, s.endBeat - s.offset))))
            .tint(.jade)
        }
      }
      controls
    }.padding(.vertical, compact ? 0 : 8)
  }
  var controls: some View {
    HStack(spacing: 8) {
      Button {
        s.open(.tones)
      } label: {
        Label(s.tone.title, systemImage: "pianokeys").frame(minHeight: 38)
      }.foregroundStyle(Color.fog)
      Spacer()
      if s.mode != .free {
        if !s.active {
          Menu {
            ForEach([0.5, 0.75, 1.0], id: \.self) { v in
              Button("\(v.formatted())×") {
                s.reset()
                s.speed = v
              }
            }
          } label: {
            Text("\(s.speed.formatted())×").monospacedDigit().padding(7)
          }
        }
        icon("arrow.counterclockwise", "从头开始") {
          s.reset()
          s.remember()
        }
        if !s.active || s.demo {
          Button(s.demo ? "停示范" : "听示范") { s.go(demo: true) }.foregroundStyle(Color.jade)
        }
      } else {
        Button(s.pedal ? "延音开" : "延音关") { s.setPedal(!s.pedal) }.foregroundStyle(
          s.pedal ? Color.honey : Color.fog)
      }
      Button {
        if s.mode == .free && s.active { s.finish() } else if s.active { s.pause() } else { s.go() }
      } label: {
        Label(
          s.mode == .free ? (s.active ? "结束" : "录制") : (s.active ? "暂停" : (s.paused ? "继续" : "开始")),
          systemImage: s.active
            ? (s.mode == .free ? "stop.fill" : "pause.fill")
            : s.mode == .free ? "record.circle" : "play.fill"
        )
        .padding(.horizontal, 13).frame(height: 39).background(Color.jade, in: Capsule())
        .foregroundStyle(Color.sea)
      }.disabled(s.demo)
    }.font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.70)
  }
  func keyboard(_ compact: Bool) -> some View {
    VStack(spacing: compact ? 2 : 12) {
      Rectangle().fill(.white.opacity(0.14)).frame(height: 1)
      if !compact {
        HStack {
          Text(s.status).foregroundStyle(s.wrong == nil ? Color.jade : Color.orange)
          Spacer()
          if s.mode != .free {
            if s.looping { Text("第 \(s.cycle) 遍") }
            if let n = s.target { Text(nameOf(n.key)).foregroundStyle(Color.jade) }
            if let n = s.next { Text("下一音  " + nameOf(n.key)).foregroundStyle(Color.honey) }
          } else {
            Text(s.pedal ? "延音已开启" : "多点触控").foregroundStyle(Color.fog)
          }
        }.font(.subheadline.bold()).padding(.horizontal, 3)
      }
      PianoKeys(s: s).padding(.bottom, compact ? 1 : 9)
    }.padding(.top, compact ? 0 : 6)
  }
}
func clock(_ t: Double) -> String { String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60) }
