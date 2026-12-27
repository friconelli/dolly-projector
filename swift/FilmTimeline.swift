import SwiftUI

struct FilmTimeline: View {
    @ObservedObject var engine: Engine
    @ObservedObject var reader: PeakReader
    @AppStorage("timelineLock") private var locked = false
    @State private var fine = false
    @State private var hover: Double?
    @State private var drag: Double?
    @State private var picture: NSImage?
    @State private var wheel: Any?
    @State private var marks = [Double]()
    var s: Snap { engine.snap }
    var fps: Double { max(1,s.info.fps ?? 24) }
    var length: Double { max(0.01, fine ? min(s.dur,48/fps) : s.dur) }
    var start: Double { fine ? max(0,min(s.time-length/2,s.dur-length)) : 0 }
    func stopWheel() {
        if let wheel { NSEvent.removeMonitor(wheel); self.wheel = nil }
    }
    func seek(_ time: Double) {
        guard !locked, s.mode == "playing" else { return }
        engine.send(["a": fine ? "fineSeek" : "seek","v":time,"m":"absolute+exact"])
    }
    var body: some View {
        HStack(spacing:8) {
            Button { fine.toggle() } label: { Image(systemName:fine ? "minus.magnifyingglass" : "plus.magnifyingglass") }
                .help(tr("Zoom su 48 fotogrammi"))
            GeometryReader { g in
                let w = max(1,g.size.width)
                let origin = start, span = length
                let point = { (x: CGFloat) -> Double in
                    let t = origin + min(1,max(0,Double(x/w))) * span
                    return min(max(0,s.dur-0.001), fine ? (t*fps).rounded()/fps : t)
                }
                let overview = reader.overview
                Canvas { c,size in
                    func x(_ t: Double) -> CGFloat { CGFloat((t-origin)/span)*size.width }
                    func line(_ t: Double,_ color: Color,_ width: CGFloat = 2) {
                        c.fill(Path(CGRect(x:x(t),y:0,width:width,height:size.height)),with:.color(color))
                    }
                    c.fill(Path(CGRect(origin:.zero,size:size)),with:.color(.black.opacity(0.8)))
                    c.fill(Path(CGRect(x:0,y:0,width:x(s.time),height:size.height)),with:.color(.teal.opacity(0.25)))
                    if fine {
                        for i in 0...48 { line((floor(origin*fps)+Double(i))/fps,.white.opacity(0.35),1) }
                    } else {
                        for peak in overview {
                            let h = size.height * CGFloat(min(1,max(0.04,(peak.db+60)/60)))
                            let color: Color = peak.db >= reader.high ? .red : peak.db <= reader.low && peak.db > -60 ? .blue : .mint.opacity(0.55)
                            c.fill(Path(CGRect(x:x(peak.time+s.d("audio-delay")),y:(size.height-h)/2,width:max(1,size.width/CGFloat(min(1600,max(1,s.dur*9)))),height:h)),with:.color(color))
                        }
                    }
                    for chapter in s.chapters { line(chapter.s,.purple,3) }
                    for mark in marks { line(mark,.pink,3) }
                    if s.items.indices.contains(s.idx), let split = s.items[s.idx].split, split > 0 { line(split,.orange,4) }
                    if let hover { line(hover,.white.opacity(0.5),1) }
                    line(drag ?? s.time,.white,3)
                }.clipShape(RoundedRectangle(cornerRadius:4)).contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hover = point(p.x)
                    case .ended: hover = nil
                    }
                }
                .gesture(DragGesture(minimumDistance:0).onChanged { if !locked { drag = point($0.location.x) } }
                    .onEnded { _ in if let drag { seek(drag) }; drag = nil })
                .overlay(alignment:.topLeading) {
                    if let t = drag ?? hover, s.mode == "playing" {
                        VStack(spacing:3) {
                            if let picture { Image(nsImage:picture).resizable().scaledToFit().frame(width:144,height:81) }
                            Text(tc(t) + String(format:".%03d",Int(t*1000)%1000)).monospacedDigit()
                        }.padding(5).frame(width:156).background(.black.opacity(0.92),in:RoundedRectangle(cornerRadius:7))
                        .foregroundStyle(.white).offset(x:max(0,min(w-156,CGFloat((t-origin)/span)*w-78)),y:picture == nil ? -34 : -119)
                        .allowsHitTesting(false)
                    }
                }
            }.frame(height:24)
            Menu {
                Button(tr("Aggiungi segnalibro")) { marks.append(s.time); marks.sort() }
                ForEach(marks.indices,id:\.self) { i in Button(tc(marks[i])) { seek(marks[i]) }.disabled(locked) }
                if !marks.isEmpty { Button(tr("Cancella segnalibri")) { marks = [] } }
            } label: { Image(systemName:"bookmark") }.fixedSize()
        }.controlSize(.small).disabled(s.mode != "playing" || s.dur <= 0)
        .onChange(of: fine && hover != nil && !locked && s.mode == "playing") { active in
            stopWheel()
            if active {
                let target = engine
                var distance = 0.0
                wheel = NSEvent.addLocalMonitorForEvents(matching:.scrollWheel) { event in
                    guard event.window == NSApp.keyWindow, event.momentumPhase.isEmpty else { return event }
                    let delta = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) ? -event.scrollingDeltaY : event.scrollingDeltaX
                    distance += delta
                    if abs(distance) >= (event.hasPreciseScrollingDeltas ? 14 : 1) {
                        target.send(["a":distance > 0 ? "frame" : "frameback"])
                        distance = 0
                    }
                    return nil
                }
            }
        }
        .onDisappear { stopWheel() }
        .onChange(of:s.mediaPath) { _ in marks = []; picture = nil; fine = false; hover = nil; drag = nil }
        .task(id:drag ?? hover) {
            picture = nil
            guard let t = drag ?? hover, let path = s.mediaPath, s.mode == "playing" else { return }
            try? await Task.sleep(nanoseconds:220_000_000)
            guard !Task.isCancelled else { return }
            let binary = engine.playerBinary
            let result = await Task.detached(priority:.utility) { ClipDetails.probe(path,binary,at:t) }.value
            if !Task.isCancelled { picture = result.image }
        }
    }
}
