import SwiftUI

struct PeakWindow: Equatable {
    let path: String
    let track: Int
    let start: Int
    var duration: Double = 0
}

struct AudioPeak {
    let time: Double
    let db: Double

    var left: Double = -100
    var right: Double = -100
    var loudness: Double = -100

    static func parse(_ data: Data) -> [AudioPeak] {
        var time: Double?, left: Double?, right: Double?, loudness: Double?
        var peaks = [AudioPeak]()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if let range = line.range(of: "pts_time:") {
                left = nil; right = nil; loudness = nil
                time = Double(line[range.upperBound...].trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("lavfi.astats.1.RMS_level=") { left = Double(line.split(separator:"=").last!)
            } else if line.hasPrefix("lavfi.astats.2.RMS_level=") { right = Double(line.split(separator:"=").last!)
            } else if line.hasPrefix("lavfi.r128.M=") { loudness = Double(line.split(separator:"=").last!)
            } else if line.hasPrefix("lavfi.astats.Overall.Peak_level="),
                      let t = time, t.isFinite, let db = Double(line.split(separator: "=").last!), !db.isNaN {
                peaks.append(AudioPeak(time: t, db: max(-100, min(30, db)), left:left ?? db, right:right ?? left ?? db, loudness:loudness ?? -100))
            }
        }
        return peaks
    }
}

final class PeakReader: ObservableObject {
    @Published var peaks = [AudioPeak]()
    @Published var overview = [AudioPeak]()
    @Published var high = UserDefaults.standard.object(forKey:"alertHigh") as? Double ?? -3
    @Published var low = UserDefaults.standard.object(forKey:"alertLow") as? Double ?? -30
    @Published var loading = false
    private var process: Process?
    private var current: PeakWindow?
    private var scan: Process?
    private var token = UUID()

    // Analisi progressiva, un solo processo in background e blocchi di memoria limitati.
    func scanFilm(_ window: PeakWindow?, binary: String, duration: Double) {
        if let scan, scan.isRunning { scan.terminate() }
        token = UUID(); overview = []
        guard let window, duration > 0 else { return }
        scanPart(window, binary, duration, 0, token)
    }
    private func scanPart(_ window: PeakWindow, _ binary: String, _ duration: Double, _ start: Int, _ id: UUID) {
        guard token == id, Double(start) < duration else { return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath:binary)
        p.arguments = ["--no-config","--really-quiet","--no-video","--no-sub","--ao=null","--ao-null-untimed=yes",
                       "--aid=\(window.track)","--start=\(start)","--length=180",
                       "--af=lavfi=[asetnsamples=n=4800,astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=Peak_level,ametadata=mode=print:key=lavfi.astats.Overall.Peak_level:file=-:direct=1]","--",window.path]
        p.qualityOfService = .utility; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return }
        scan = p
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let all = AudioPeak.parse(pipe.fileHandleForReading.readDataToEndOfFile())
            p.waitUntilExit()
            let grouped = Dictionary(grouping:all) { Int($0.time * 1600 / duration) }
            let reduced = grouped.keys.sorted().compactMap { grouped[$0]?.max { $0.db < $1.db } }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == id, !all.isEmpty else { return }
                self.overview += reduced
                self.scanPart(window,binary,duration,start+180,id)
            }
        }
    }

    func read(_ window: PeakWindow?, binary: String) {
        if let process, process.isRunning { process.terminate() }
        process = nil
        if current?.path != window?.path || current?.track != window?.track { peaks = [] }
        current = window
        loading = false
        guard let window else { return }
        // Un minuto più 120 s di sovrapposizione per mantenere visibile il futuro al cambio di blocco.
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.qualityOfService = .utility
        p.arguments = ["--no-config", "--really-quiet", "--no-video", "--no-sub", "--ao=null", "--ao-null-untimed=yes",
                       "--aid=\(window.track)", "--start=\(window.start)", "--length=180",
                       "--af=lavfi=[ebur128=metadata=1,astats=metadata=1:reset=1:measure_perchannel=RMS_level:measure_overall=Peak_level,ametadata=mode=print:file=-:direct=1]",
                       "--", window.path]
        p.standardOutput = pipe
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { peaks = []; return }
        process = p
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = AudioPeak.parse(pipe.fileHandleForReading.readDataToEndOfFile())
            p.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === p else { return }
                self.process = nil
                self.peaks = result
                self.loading = false
            }
        }
    }
}

struct MixerAlert {
    let high: Bool
    let seconds: Int

    static func next(_ peaks: [AudioPeak], now: Double, speed: Double, high: Double, low: Double, showHigh: Bool, showLow: Bool, lead: Int) -> MixerAlert? {
        let rate = max(0.01, speed)
        let limit = now + Double(lead) * rate
        func alert(_ high: Bool, _ time: Double) -> MixerAlert {
            MixerAlert(high: high, seconds: max(0, Int(ceil((time - now) / rate))))
        }
        // Un picco imminente ha precedenza su qualsiasi suggerimento di alzare.
        if showHigh, let peak = peaks.first(where: { $0.time >= now - 0.4 && $0.time <= limit && $0.db >= high }) {
            return alert(true, peak.time)
        }
        guard showLow else { return nil }
        var start: Double?
        var last = -1.0
        for p in peaks where p.time >= now - 3 && p.time <= limit + 3 {
            if p.time - last > 0.25 { start = nil }
            last = p.time
            guard p.db > -60 && p.db <= low else { start = nil; continue }
            let t = start ?? p.time
            start = t
            if t > limit { break }
            if p.time - t >= 3 && p.time >= now + 0.5 { return alert(false, t) }
        }
        return nil
    }
}

struct AudioOverview: View {
    let snapshot: Snap
    let binary: String
    @ObservedObject var reader: PeakReader
    @AppStorage("audioSpan") private var span = 30
    @AppStorage("showMixerAlerts") private var alerts = true
    @AppStorage("showHighAlerts") private var showHigh = true
    @AppStorage("showLowAlerts") private var showLow = true
    @AppStorage("mixerAlertLead") private var lead = 10
    @State private var options = false

    private var enabled: Binding<Bool> {
        Binding(get: { alerts && (showHigh || showLow) }, set: { value in
            if value && !showHigh && !showLow { showHigh = true; showLow = true }
            alerts = value
        })
    }

    private var alertControls: some View {
        VStack(alignment:.leading, spacing:12) {
            Toggle(tr("Mostra suggerimenti audio"), isOn:enabled).toggleStyle(.switch)
            Group {
                Toggle(tr("Avvisi volume alto"),isOn:$showHigh)
                Toggle(tr("Avvisi volume basso"),isOn:$showLow)
                Text(tr("Anticipo avvisi"))
                Picker(tr("Anticipo avvisi"), selection:$lead) {
                    ForEach([5,10,15,30],id:\.self) { Text("\($0) s").tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
            }.disabled(!alerts)
        }
    }
    private var film: PeakWindow? {
        guard let w = window, snapshot.dur > 0 else { return nil }
        return PeakWindow(path:w.path,track:w.track,start:0,duration:snapshot.dur)
    }
    private var now: Double { max(0, snapshot.time - snapshot.d("audio-delay")) }
    private var window: PeakWindow? {
        guard snapshot.mode == "playing", let path = snapshot.mediaPath,
              let track = snapshot.audio.first(where: { $0.sel }) else { return nil }
        return PeakWindow(path: path, track: track.id, start: Int(now) / 60 * 60)
    }
    @State private var sampledAt = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: snapshot.pause || window == nil)) { tick in
            let elapsed = snapshot.pause ? 0 : min(1, max(0, tick.date.timeIntervalSince(sampledAt)))
            chart(at: now + elapsed * snapshot.d("speed", 1))
        }
        .onChange(of: snapshot.time) { _ in sampledAt = Date() }
        .onAppear { reader.read(window, binary: binary); reader.scanFilm(film,binary:binary,duration:snapshot.dur) }
        .onChange(of:film) { reader.scanFilm($0,binary:binary,duration:$0?.duration ?? 0) }
        .onChange(of: window) { reader.read($0, binary: binary) }
        .onDisappear { reader.read(nil, binary: binary); reader.scanFilm(nil,binary:binary,duration:0) }
    }
    private func chart(at now: Double) -> some View {
        let visible = reader.peaks.filter { $0.time >= now - 0.1 && $0.time < now + Double(span) }
        let peak = visible.max { $0.db < $1.db }
        return VStack(spacing: 5) {
            HStack {
                Label(tr("Audio sorgente"), systemImage: "waveform")
                Button { enabled.wrappedValue.toggle() } label: {
                    Image(systemName:enabled.wrappedValue ? "bell.fill" : "bell.slash")
                        .foregroundStyle(enabled.wrappedValue ? Color.accentColor : .secondary)
                        .frame(width:22,height:20)
                }.buttonStyle(.plain)
                .help(enabled.wrappedValue ? tr("Nascondi suggerimenti audio") : tr("Mostra suggerimenti audio"))
                .accessibilityLabel(enabled.wrappedValue ? tr("Nascondi suggerimenti audio") : tr("Mostra suggerimenti audio"))
                Button("\(span) s · ⚙") { options.toggle() }.controlSize(.small).popover(isPresented:$options) {
                    VStack(alignment:.leading,spacing:12) {
                        Picker(tr("Vista"),selection:$span) { ForEach([30,60,120],id:\.self) { Text("\($0) s").tag($0) } }.pickerStyle(.segmented)
                        Divider()
                        alertControls
                        Divider()
                        Stepper("↑  \(Int(reader.high)) dBFS",value:$reader.high,in: -18...0,step:1)
                        Stepper("↓  \(Int(reader.low)) dBFS",value:$reader.low,in: -55...(-20),step:1)
                    }.padding().frame(width:315)
                }.onChange(of:reader.high) { UserDefaults.standard.set($0,forKey:"alertHigh") }
                .onChange(of:reader.low) { UserDefaults.standard.set($0,forKey:"alertLow") }
                Spacer()
                if let current = visible.first, abs(current.time-now) < 0.25 {
                    Text(String(format:"%.1f LUFS",current.loudness)).help("LUFS M · 400 ms")
                }
                if let peak {
                    Text(String(format: "%+.1f dBFS   +%.1f s", peak.db, max(0, peak.time - now)))
                        .foregroundStyle(color(peak.db))
                } else {
                    Text(reader.loading ? tr("Analisi audio…") : tr("Nessun dato audio")).foregroundStyle(.secondary)
                }
            }.font(.system(size: 12, weight: .semibold)).monospacedDigit()
            HStack(spacing:4) {
            if let current = visible.first, abs(current.time-now) < 0.25 {
                let recent = reader.peaks.filter { $0.time <= current.time && $0.time > current.time - 0.3 }
                meter("L",rms(recent.map { $0.left }))
                meter("R",rms(recent.map { $0.right }))
            }
            Canvas { context, size in
                for i in 0...6 {
                    let x = size.width * CGFloat(i) / 6
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.18)))
                }
                for sample in visible {
                    let x = size.width * CGFloat(sample.time - now) / CGFloat(span)
                    let h = max(1, size.height * CGFloat(min(1, max(0, (sample.db + 60) / 60))))
                    context.fill(Path(CGRect(x: max(0,x), y: size.height-h, width: max(1,size.width/CGFloat(span*10)), height: h)), with: .color(color(sample.db)))
                }
            }.frame(height: 36).background(Color.black.opacity(0.82)).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            HStack { Text(tr("Ora")); Spacer(); Text("+\(span/3) s"); Spacer(); Text("+\(span*2/3) s"); Spacer(); Text("+\(span) s") }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .overlay(alignment: .top) {
            if enabled.wrappedValue, window != nil, !snapshot.pause, !snapshot.b("mute"), snapshot.faded != true,
               let warning = MixerAlert.next(reader.peaks, now: now, speed: snapshot.d("speed", 1), high:reader.high, low:reader.low, showHigh:showHigh, showLow:showLow, lead:lead) {
                HStack(spacing: 10) {
                    Image(systemName: warning.high ? "speaker.wave.3.fill" : "speaker.wave.1.fill")
                    Text(warning.high ? tr("Picco alto · Valuta di abbassare") : tr("Audio basso · Valuta di alzare"))
                    let event = now + Double(warning.seconds)*snapshot.d("speed",1)
                    let run = reader.peaks.drop(while: { $0.time < event-1 }).drop(while: { warning.high ? $0.db < reader.high : $0.db > reader.low || $0.db <= -60 }).prefix(while: { warning.high ? $0.db >= reader.high : $0.db <= reader.low && $0.db > -60 })
                    if run.count > 1 { Text(String(format:"≈ %.1f s",Double(run.count)*0.1/snapshot.d("speed",1))) }
                    Text(warning.seconds == 0 ? tr("Ora") : trf("tra %d s", warning.seconds))
                        .monospacedDigit().padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.25), in: Capsule())
                }
                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(warning.high ? Color(red: 0.72, green: 0.11, blue: 0.10) : Color(red: 0.04, green: 0.32, blue: 0.65), in: Capsule())
                .shadow(radius: 3).offset(y: -62).allowsHitTesting(false)
            }
        }
        .help(tr("Picchi prima del mixer. Giallo da −6 dBFS, rosso da −1 dBFS."))
    }
    private func rms(_ values: [Double]) -> Double {
        let power = values.reduce(0.0) { $0 + pow(10,$1/10) }
        return 10 * log10(max(1e-10,power / Double(max(1,values.count))))
    }
    private func meter(_ name: String,_ db: Double) -> some View {
        ZStack(alignment:.bottom) {
            Rectangle().fill(.black)
            Rectangle().fill(color(db)).frame(height:36*min(1,max(0,(db+60)/60)))
            Text(name).font(.system(size:9,weight:.bold)).foregroundStyle(.white).shadow(radius:2)
        }.frame(width:13,height:36).help(String(format:"%@ %.1f dBFS RMS · 300 ms",name,db))
    }
    private func color(_ db: Double) -> Color { db >= -1 ? .red : db >= -6 ? .yellow : .mint }
}
