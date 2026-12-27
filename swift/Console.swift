import SwiftUI
import CoreGraphics

struct ClipDetails {
    var image: NSImage?
    var duration: Double?
    var audio = ""
    var subtitles = false

    // Player isolato, senza audio e senza finestra. Non sposta il cursore in sala.
    static func probe(_ path: String, _ binary: String, at: Double = 0) -> ClipDetails {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["--no-config","--no-audio","--vo=image","--vo-image-outdir=\(dir.path)",
                       "--vf=scale=240:-2","--frames=1","--start=\(at)","--no-msg-color",
                       "--term-playing-msg=META ${=duration}","--",path]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        p.qualityOfService = .utility
        do { try p.run() } catch { return ClipDetails() }
        DispatchQueue.global().asyncAfter(deadline: .now()+12) { if p.isRunning { p.terminate() } }
        let lines = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).components(separatedBy: .newlines)
        p.waitUntilExit()
        let data = try? Data(contentsOf:dir.appendingPathComponent("00000001.jpg"))
        var result = ClipDetails(image:data.flatMap { NSImage(data:$0) })
        for line in lines {
            if line.hasPrefix("META "), let d = Double(line.dropFirst(5)), d.isFinite && d > 0 { result.duration = d }
            if line.contains("--aid=") && result.audio.isEmpty {
                result.audio = line.components(separatedBy: "--alang=").dropFirst().first?.components(separatedBy: " ").first ?? "Audio"
            }
            if line.contains("--sid=") { result.subtitles = true }
        }
        return result
    }
}

final class ShowPlan: ObservableObject {
    @Published var clips = [String: ClipDetails]()
    @Published var times = [Int:String]()
    @Published var end = "—"
    private let queue = DispatchQueue(label: "dolly.probe", qos: .utility)
    private var pending = Set<String>()
    private var lastPaths = [String]()
    private let formatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    func refresh(_ s: Snap, binary: String) {
        let paths = s.paths ?? []
        if paths != lastPaths {
            lastPaths = paths
            let active = Set(paths)
            clips = clips.filter { active.contains($0.key) }
        }
        for (i,path) in paths.enumerated() where s.items.indices.contains(i) && s.items[i].ok && !path.isEmpty && clips[path] == nil && pending.insert(path).inserted {
            queue.async {
                let target = Dcp.isCPLPath(path) ? (try? Dcp.prepare(cpl: path, cacheDir: Engine.homePath + "/dcp-cache").edl) ?? path : path
                let result = ClipDetails.probe(target, binary)
                DispatchQueue.main.async { if self.lastPaths.contains(path) { self.clips[path] = result }; self.pending.remove(path) }
            }
        }
        let first = s.mode == "gap" ? s.next : s.mode == "idle" ? 0 : s.idx
        var rows = [Int:String](), finish = "—"
        var t = Date()
        if s.mode == "gap" { t.addTimeInterval(s.left) }
        for i in s.items.indices where i >= first {
            let item = s.items[i], current = i == first && ["playing","wait"].contains(s.mode)
            if !current && (i != first || s.mode != "gap") { t.addTimeInterval(item.pre ?? s.defpre) }
            let start = current ? "▶" : formatter.string(from:t)
            var remaining = current ? s.left : item.secs
            if item.kind == "film" {
                let duration = current && s.mode == "playing" ? s.dur : paths.indices.contains(i) ? clips[paths[i]]?.duration ?? 0 : 0
                guard duration > 0, item.loop >= 0, !(current && s.s("loop-file") == "inf") else { finish = "—"; break }
                let at = current ? (s.mode == "wait" ? item.split ?? 0 : s.time) : 0
                remaining = (duration * Double(item.loop+1) - at) / max(0.25,s.d("speed",1))
                if current && s.mode == "wait" { remaining += s.left }
                else if let split = item.split, split > at && split < duration { remaining += item.secs }
            } else if item.kind == "immagine" && item.secs <= 0 { finish = "∞"; break }
            t.addTimeInterval(max(0,remaining))
            finish = formatter.string(from:t)
            rows[i] = start + " – " + finish
            if !s.auto && s.mode != "idle" { break }
            t.addTimeInterval(item.post ?? s.defpost)
        }
        if rows != times { times = rows }
        let final = s.loop && s.auto ? "∞" : finish
        if end != final { end = final }
    }
}

struct ConsoleBar: View {
    @ObservedObject var engine: Engine
    @ObservedObject var live: LivePreview
    @EnvironmentObject var plan: ShowPlan
    @Binding var studio: Bool
    @Binding var left: Bool
    @Binding var right: Bool
    @State private var checks = false
    @AppStorage("timelineLock") var locked = false
    var body: some View {
        HStack(spacing: 10) {
            Button { left.toggle() } label: { Image(systemName:"sidebar.left") }.help(tr("Scaletta"))
            Picker("", selection: $studio) {
                Text(tr("Preparazione")).tag(false); Text(tr("Regia")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width:210)
            .onChange(of: studio) { value in left = !value; right = !value; locked = value }
            Button { checks.toggle() } label: { Label(tr("Verifica proiezione"), systemImage:"checklist") }
                .popover(isPresented:$checks) { FlightCheck(s:engine.snap, live:live, screen:engine.outputScreen) }
            Spacer()
            EventStrip(engine:engine)
            Spacer()
            Text(tr("Fine") + " ≈ " + plan.end).monospacedDigit().bold()
            Button { locked.toggle() } label: { Label(locked ? tr("Bloccata") : tr("Timeline"), systemImage:locked ? "lock.fill" : "lock.open") }
                .foregroundStyle(locked ? Color.orange : .primary).help(tr("Blocca spostamenti e passi fotogramma"))
            Button { right.toggle() } label: { Image(systemName:"sidebar.right") }.help(tr("Impostazioni"))
        }.padding(.horizontal,16).padding(.vertical,6).background(.bar)
    }
}

struct EventStrip: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    func change(_ time: Double) { engine.send(["a":"setitem","i":s.idx,"split":time]) }
    var body: some View {
        if s.mode == "playing", s.items.indices.contains(s.idx) {
            let item = s.items[s.idx]
            let split = item.split ?? 0
            let speed = max(0.25,s.d("speed",1))
            if split > s.time && split < s.dur {
                let delay = (split-s.time)/speed
                Menu {
                    Text(tr("Durata") + " " + fmt(item.secs))
                    Text(tr("Ripresa") + " ≈ " + Date().addingTimeInterval(delay+item.secs).formatted(date:.omitted,time:.standard))
                    Button("−1 min") { change(split-60) }.disabled(split-60 <= s.time)
                    Button("+1 min") { change(split+60) }.disabled(split+60 >= s.dur)
                    Button(tr("Annulla intervallo")) { confirm(tr("Annullare l’intervallo?")) { change(0) } }
                } label: { Label(tr("Intervallo") + " · " + fmt(delay),systemImage:"cup.and.saucer.fill") }
                .fixedSize().foregroundStyle(.orange)
            } else {
                let next = s.auto && s.items.indices.contains(s.idx+1) ? s.items[s.idx+1].label : tr("Fine film")
                Text(tr("Prossimo evento") + " · " + next + " · " + fmt(max(0,s.dur-s.time)/speed)).lineLimit(1).monospacedDigit()
            }
        } else if s.mode == "wait" && s.left > 0 {
            Text(tr("Ripresa") + " ≈ " + Date().addingTimeInterval(s.left).formatted(date:.omitted,time:.standard)).foregroundStyle(.orange)
        }
    }
}

struct FlightCheck: View {
    let s: Snap
    @ObservedObject var live: LivePreview
    let screen: Int

    @EnvironmentObject var plan: ShowPlan
    func row(_ title: String, _ status: Int) -> some View {
        Label(title, systemImage: status == 2 ? "checkmark.circle.fill" : status == 1 ? "exclamationmark.triangle.fill" : "xmark.circle.fill")
            .foregroundStyle(status == 2 ? Color.green : status == 1 ? .orange : .red)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(tr("Verifica proiezione")).font(.headline)
                Spacer()
                Button { plan.clips.removeAll() } label: { Image(systemName:"arrow.clockwise") }
                    .disabled(plan.clips.isEmpty)
            }
            let screens = NSScreen.screens
            if screens.indices.contains(screen) {
                let display = screens[screen]
                let mode = CGDisplayCopyDisplayMode((display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
                let hz = mode?.refreshRate ?? 0
                row(display.localizedName + " · \(mode?.pixelWidth ?? 0)×\(mode?.pixelHeight ?? 0) · " + (hz > 0 ? String(format:"%.2f Hz",hz) : "Hz —"), screens.count > 1 ? 2 : 1)
            } else { row(tr("Schermo non disponibile"),0) }
            let device = s.s("audio-device")
            let output = s.adevs.first { $0.id == device }
            row("Audio · " + (output?.t ?? device), output == nil ? 0 : device == "auto" ? 1 : 2)
            row(tr("Anteprima") + " · \(live.fps) fps",live.status == .live ? 2 : 1)
            if s.loop || !s.auto { row(s.loop ? tr("Ripeti la scaletta") : tr("Avanzamento manuale"),1) }
            if s.b("mute") { row(tr("Muto"),1) }
            if s.items.isEmpty { row(tr("Scaletta vuota"),0) }
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    ForEach(s.items.indices,id:\.self) { i in
                        let it = s.items[i]
                        let clip = plan.clips[s.paths?[i] ?? ""]
                        if !it.ok { row(it.label + " · " + tr("File mancante"),0) }
                        else if let bg = it.bg, !bg.isEmpty && !FileManager.default.fileExists(atPath:bg) { row(it.label + " · " + tr("Sfondo mancante"),0) }
                        else if it.loop < 0 || (it.kind == "immagine" && it.secs == 0) { row(it.label + " · ∞",1) }
                        else if it.kind == "film" && clip == nil { row(it.label + " …",1) }
                        else if it.kind == "film" && clip?.duration == nil { row(it.label + " · " + tr("Da verificare"),0) }
                        else if it.kind == "film" && clip?.audio.isEmpty == true { row(it.label + " · " + tr("Senza audio"),1) }
                        else if let split = it.split, split > 0 && split >= (clip?.duration ?? .infinity) { row(it.label + " · " + tr("Intervallo fuori durata"),0) }
                        else { row(it.label,2) }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:180)
        }.padding(18).frame(width:410)
    }
}
