import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: utilità
func confirm(_ message: String, ok: String = "OK", _ action: @escaping () -> Void) {
    let a = NSAlert(); a.messageText = message; a.addButton(withTitle: ok); a.addButton(withTitle: tr("Annulla"))
    if let w = NSApp.keyWindow { a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { action() } } }
    else if a.runModal() == .alertFirstButtonReturn { action() }
}
func showError(_ m: String) { let a = NSAlert(); a.messageText = tr("Errore"); a.informativeText = m; a.alertStyle = .warning; a.runModal() }
func fmt(_ s: Double) -> String {
    let t = max(0, Int(s.rounded())); let h = t / 3600, m = t % 3600 / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
func tc(_ s: Double) -> String { let t = max(0, Int(s)); return String(format: "%02d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) }
func pickFiles(folders: Bool = false, types: [String] = ["mp4", "avi", "mkv", "mov"], multiple: Bool = true, prompt: String) -> [String] {
    let p = NSOpenPanel(); p.canChooseFiles = !folders; p.canChooseDirectories = folders; p.allowsMultipleSelection = multiple; p.message = prompt
    if !folders { p.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) } }
    return p.runModal() == .OK ? p.urls.map { $0.path } : []
}
extension Color {
    /// "#RRGGBB" o "#AARRGGBB" (formato di mpv)
    init(mpv hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex; var v: UInt64 = 0; Scanner(string: h).scanHexInt64(&v)
        if h.count >= 8 { self.init(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, opacity: Double((v >> 24) & 255) / 255) }
        else { self.init(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, opacity: 1) }
    }
    func mpv(withAlpha: Bool) -> String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded()), a = Int((c.alphaComponent * 255).rounded())
        return withAlpha ? String(format: "#%02X%02X%02X%02X", a, r, g, b) : String(format: "#%02X%02X%02X", r, g, b)
    }
}
extension String { var noExt: String { (self as NSString).deletingPathExtension } }
let cueRed = Color(red: 0.88, green: 0.23, blue: 0.18)

// MARK: stile
struct Card<Content: View>: View {
    var title: String? = nil; var symbol: String? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = title { Label { Text(t).font(.system(size: 11, weight: .semibold)).textCase(.uppercase).tracking(0.6) } icon: { if let s = symbol { Image(systemName: s) } }.foregroundStyle(.secondary) }
            content
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}
struct FieldLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).frame(width: 112, alignment: .leading) }
}
struct IconButton: View {
    let symbol: String; var help = ""; var size: CGFloat = 13; var tint: Color? = nil; let action: () -> Void
    var body: some View { Button(action: action) { Image(systemName: symbol).font(.system(size: size, weight: .medium)).frame(width: 26, height: 24) }.buttonStyle(.borderless).foregroundStyle(tint ?? .secondary).help(help) }
}
struct PillToggle: View {
    let symbol: String; let label: String; @Binding var isOn: Bool; var help = ""
    var body: some View {
        Button { isOn.toggle() } label: {
            Label(label, systemImage: symbol).font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 6)
                .contentShape(Capsule()).background(Capsule().fill(isOn ? Color.accentColor.opacity(0.9) : Color.primary.opacity(0.08))).foregroundStyle(isOn ? Color.white : Color.primary)
        }.buttonStyle(.plain).help(help)
    }
}

/// Campo numerico opzionale: si conferma con Invio o uscendo dal campo; vuoto = valore generale.
struct OptField: View {
    let label: String; let value: Double?; let placeholder: String; var width: CGFloat = 76; let commit: (String) -> Void
    @State private var text = ""; @FocusState private var focus: Bool
    var body: some View {
        HStack { FieldLabel(label)
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder).frame(width: width).focused($focus).onSubmit { commit(text) } }
        .onChange(of: focus) { f in if !f { commit(text) } }
        .onAppear { text = show(value) }.onChange(of: value) { v in if !focus { text = show(v) } }
    }
    func show(_ v: Double?) -> String { v.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? "" }
}
struct TextRow: View {
    let label: String; let value: String; let placeholder: String; let commit: (String) -> Void
    @State private var text = ""; @FocusState private var focus: Bool
    var body: some View {
        HStack { FieldLabel(label)
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder).focused($focus).onSubmit { commit(text) } }
        .onChange(of: focus) { f in if !f { commit(text) } }
        .onAppear { text = value }.onChange(of: value) { v in if !focus { text = v } }
    }
}
/// Slider disegnato a mano: la traccia è una capsula pulita (niente trattini dei passi come nello Slider nativo con `step`), il cursore segue il mouse al pixel e il valore si aggancia al passo.
struct DollySlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>; var step: Double? = nil; var onEditing: (Bool) -> Void = { _ in }
    @State private var hover = false
    @State private var dragging = false
    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width - 14), span = max(1e-9, range.upperBound - range.lowerBound)
            let frac = min(1, max(0, (value - range.lowerBound) / span)), x = 7 + w * frac
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14)).frame(height: 4)
                Capsule().fill(Color.accentColor).frame(width: x, height: 4)
                Circle().fill(Color.white).overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)).shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .frame(width: dragging || hover ? 15 : 13, height: dragging || hover ? 15 : 13).offset(x: x - (dragging || hover ? 7.5 : 6.5))
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle()).onHover { hover = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    if !dragging { dragging = true; onEditing(true) }
                    var v = range.lowerBound + span * Double(min(1, max(0, (d.location.x - 7) / w)))
                    if let st = step, st > 0 { v = range.lowerBound + ((v - range.lowerBound) / st).rounded() * st }
                    v = min(range.upperBound, max(range.lowerBound, v)); if v != value { value = v } }
                .onEnded { _ in dragging = false; onEditing(false) })
        }.frame(height: 20)
    }
}
struct PropSlider: View {
    @ObservedObject var engine: Engine
    let prop: String; let label: String; let range: ClosedRange<Double>; var step = 1.0; var reset: Double? = nil; var fmtv: (Double) -> String = { String(format: "%.2f", $0) }
    @State private var drag: Double?
    var body: some View {
        let cur = drag ?? engine.snap.d(prop, reset ?? range.lowerBound)
        HStack(spacing: 8) {
            FieldLabel(label)
            DollySlider(value: Binding(get: { cur }, set: { drag = $0; engine.send(["a": "set", "p": prop, "v": $0]) }), range: range, step: step) { e in if !e { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { drag = nil } } }
            Text(fmtv(cur)).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
            if let r = reset { IconButton(symbol: "arrow.counterclockwise", help: tr("Valore iniziale"), size: 11) { engine.send(["a": "set", "p": prop, "v": r]) } }
        }
    }
}
struct PanelDivider: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    let direction: Double
    @State private var initial: Double?
    var body: some View {
        Divider().frame(width:5).contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global).onChanged { d in
                if initial == nil { initial = width }
                width = min(range.upperBound,max(range.lowerBound,(initial ?? width) + direction*d.translation.width))
            }.onEnded { _ in initial = nil })
    }
}

// MARK: vista principale
struct RootView: View {
    @ObservedObject var engine: Engine
    @StateObject private var live = LivePreview()
    @StateObject private var plan = ShowPlan()
    @State private var studio = ProcessInfo.processInfo.environment["DOLLY_STUDIO"] == "1"
    @State private var left = ProcessInfo.processInfo.environment["DOLLY_STUDIO"] != "1"
    @State private var right = ProcessInfo.processInfo.environment["DOLLY_STUDIO"] != "1"
    @AppStorage("queueWidth") private var queueWidth = 340.0
    @AppStorage("inspectorWidth") private var inspectorWidth = 370.0
    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(engine: engine)
            Divider()
            ConsoleBar(engine:engine,live:live,studio:$studio,left:$left,right:$right)
            Divider()
            GeometryReader { geo in
                let maxLeft = max(310,min(520,geo.size.width-530-(right ? 370 : 0)))
                let actualLeft = min(queueWidth,maxLeft)
                let maxRight = max(370,min(550,geo.size.width-530-(left ? actualLeft : 0)))
                HStack(spacing:0) {
                    if left {
                        ScalettaPanel(engine:engine).frame(width:actualLeft).background(.regularMaterial)
                        PanelDivider(width:$queueWidth,range:310...maxLeft,direction:1)
                    }
                    MonitorPanel(engine:engine,live:live).frame(maxWidth:.infinity,maxHeight:.infinity)
                    if right {
                        PanelDivider(width:$inspectorWidth,range:370...maxRight,direction:-1)
                        Inspector(engine:engine).frame(width:min(inspectorWidth,maxRight)).background(.regularMaterial)
                    }
                }
            }
        }
        .environmentObject(plan)
        .frame(minWidth: 1240, minHeight: 720).background(Color(nsColor: .windowBackgroundColor)).ignoresSafeArea(.container, edges: .top)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in refreshLive() }
        .onAppear { refreshLive() }
        .onChange(of: live.status) { _ in refreshLive() }
        .onChange(of: engine.snap.mode) { _ in refreshLive() }
        .onChange(of: engine.snap.pid) { _ in refreshLive() }
    }
    func refreshLive() {
        plan.refresh(engine.snap,binary:engine.playerBinary)
        let on = UserDefaults.standard.object(forKey: "preview") as? Bool ?? true
        live.update(pid: engine.snap.pid, enabled: on && engine.snap.mode != "idle")
        engine.setPreview(on && live.status != .live)   // le immagini a scatti servono solo se la cattura fluida non è attiva
    }
}

/// Zona che trascina la finestra (la barra del titolo di sistema non c'è più) e zoom con doppio clic.
struct WindowDragArea: NSViewRepresentable {
    final class V: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { window?.performZoom(nil) } else { super.mouseDown(with: e) } }
    }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
}
struct HeaderBar: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    var current: String { s.items.indices.contains(s.idx) ? s.items[s.idx].label : "" }
    var body: some View {
        HStack(spacing: 12) {
            Circle().strokeBorder(cueRed, lineWidth: 3.5).frame(width: 15, height: 15)
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Spacer()
            if let e = s.err { Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).lineLimit(1) }
            else if s.restarts > 0 { Text(trf("player riavviato %d×", s.restarts)).font(.callout).foregroundStyle(.secondary) }
            if let r = s.resume, s.mode == "idle", s.items.indices.contains(r.idx) {
                Button { engine.send(["a": "resume"]) } label: { Label(trf("Riprendi %@ da %@", s.items[r.idx].label, fmt(r.pos)), systemImage: "arrow.clockwise") }.buttonStyle(.bordered)
            }
            HStack(spacing: 6) { Circle().fill(color).frame(width: 8, height: 8); Text(pill).font(.system(size: 12, weight: .semibold)) }
                .padding(.horizontal, 12).padding(.vertical, 5).background(Capsule().fill(color.opacity(0.14))).foregroundStyle(color)
        }.padding(.leading, 84).padding(.trailing, 16).padding(.vertical, 10).frame(minHeight: 52)   // 84 pt a sinistra: lasciano posto ai tre pulsanti della finestra
        .background(WindowDragArea())
    }
    var title: String {
        switch s.mode {
        case "gap": return s.label.isEmpty ? tr("Nero") : s.label
        case "playing", "wait": return current
        default: return s.items.indices.contains(s.sel) ? tr("Prossimo: ") + s.items[s.sel].label : tr("Nessun elemento")
        }
    }
    var looping: Bool { let v = s.s("loop-file"); return !v.isEmpty && v != "no" }
    var pill: String {
        if !s.ok { return tr("player non risponde") }
        switch s.mode {
        case "gap": return trf("NERO %d″", Int(s.left))
        case "wait": return s.showingImage ? (s.left > 0 ? trf("IMMAGINE %@", fmt(s.left)) : tr("IMMAGINE")) : trf("INTERVALLO %@", fmt(s.left))
        case "playing": return s.pause ? tr("IN PAUSA") : (looping ? tr("IN ONDA · RIPETE") : tr("IN ONDA"))
        default: return tr("PRONTO")
        }
    }
    var color: Color { !s.ok ? .red : s.mode == "playing" ? (s.pause ? .orange : cueRed) : (s.mode == "gap" || s.mode == "wait") ? .orange : .secondary }
}

// MARK: scaletta
/// File trascinati dal Finder: ritorna i percorsi (file o cartelle) dopo averli letti da tutti gli NSItemProvider.
func fileURLs(from providers: [NSItemProvider], done: @escaping ([String]) -> Void) {
    var paths: [String] = []; let g = DispatchGroup(); let lock = NSLock()
    for p in providers where p.canLoadObject(ofClass: URL.self) {
        g.enter(); _ = p.loadObject(ofClass: URL.self) { u, _ in if let u = u, u.isFileURL { lock.lock(); paths.append(u.path); lock.unlock() }; g.leave() }
    }
    g.notify(queue: .main) { done(paths.sorted()) }   // in ordine di nome, come nelle cartelle
}

/// Maniglia di trascinamento come vista AppKit: riceve direttamente pressione, trascinamento e rilascio del mouse (nessun gesto SwiftUI che altri gesti della riga potrebbero intercettare).
final class GripNSView: NSView {
    var onMove: (CGFloat) -> Void = { _ in }, onEnd: (CGFloat) -> Void = { _ in }
    private var startY: CGFloat = 0
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with e: NSEvent) { startY = e.locationInWindow.y }
    override func mouseDragged(with e: NSEvent) { onMove(startY - e.locationInWindow.y) }   // verso il basso = positivo
    override func mouseUp(with e: NSEvent) { onEnd(startY - e.locationInWindow.y) }
}
struct GripHandle: NSViewRepresentable {
    var onMove: (CGFloat) -> Void; var onEnd: (CGFloat) -> Void
    func makeNSView(context: Context) -> GripNSView { let v = GripNSView(); v.onMove = onMove; v.onEnd = onEnd; return v }
    func updateNSView(_ v: GripNSView, context: Context) { v.onMove = onMove; v.onEnd = onEnd }
}

/// Riordino con il trascinamento: le righe segnalano il loro rettangolo (nello spazio "scaletta") e il gesto della maniglia trova la riga sotto il puntatore.
struct RowFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}
/// Riga più vicina alla coordinata y (è dove finisce l'elemento trascinato).
func rowIndex(at y: CGFloat, frames: [Int: CGRect], count: Int) -> Int {
    var best = 0, bestD = CGFloat.infinity
    for (i, f) in frames where i < count { let d = abs(f.midY - y); if d < bestD { bestD = d; best = i } }
    return best
}
/// Posizione di inserimento (0...count) per file lasciati a quota y: prima della prima riga il cui centro sta sotto y.
func insertionIndex(at y: CGFloat, frames: [Int: CGRect], count: Int) -> Int {
    for i in 0..<count { if let f = frames[i], y < f.midY { return i } }
    return count
}

/// File o cartelle trascinati dal Finder sulla scaletta: vengono inseriti nel punto in cui si rilasciano.
struct FinderDrop: DropDelegate {
    let engine: Engine; let insertion: (CGFloat) -> Int; @Binding var at: Int?
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropUpdated(info: DropInfo) -> DropProposal? { at = insertion(info.location.y); return DropProposal(operation: .copy) }
    func dropExited(info: DropInfo) { at = nil }
    func performDrop(info: DropInfo) -> Bool {
        let idx = insertion(info.location.y); at = nil
        fileURLs(from: info.itemProviders(for: [.fileURL])) { engine.send(["a": "add", "paths": $0, "at": idx]) }
        return true
    }
}

struct ScalettaPanel: View {
    @ObservedObject var engine: Engine
    @State private var dropTarget = false
    @State private var dragFrom: Int?; @State private var dragTo: Int?; @State private var dragDY: CGFloat = 0   // riordino in corso
    @State private var rowFrames: [Int: CGRect] = [:]; @State private var fileAt: Int?; @State private var dragHome: CGFloat = 0   // centro della riga trascinata PRIMA di spostarla (la sua posizione misurata cambia mentre la si sposta)                              // rettangoli delle righe; punto di inserimento dei file dal Finder
    var s: Snap { engine.snap }
    @State private var nameText = ""; @FocusState private var nameFocus: Bool
    @State private var gear: Int?
    @State private var showPause = false; @State private var showBlack = false
    @State private var bsec = "5"
    /// Riga su cui cadrebbe l'elemento i trascinato di dy punti. La riga trascinata si confronta con la sua posizione di partenza: quella misurata include già lo spostamento.
    func dropRow(_ i: Int, _ dy: CGFloat) -> Int {
        var f = rowFrames
        if let r = f[i] { f[i] = CGRect(x: r.minX, y: dragHome - r.height / 2, width: r.width, height: r.height) }
        return rowIndex(at: dragHome + dy, frames: f, count: s.items.count)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(.secondary)
                TextField(tr("Nome della scena"), text: $nameText).textFieldStyle(.plain).font(.system(size: 14, weight: .semibold)).focused($nameFocus).onSubmit { engine.send(["a": "rename", "v": nameText]) }
                Menu {
                    Button(tr("Salva la scena")) { engine.send(["a": "rename", "v": nameText]); engine.send(["a": "pl_save", "name": nameText]) }
                    Menu(tr("Apri una scena salvata")) { ForEach(s.saved, id: \.self) { n in Button(n) { confirmIf(!s.items.isEmpty, trf("Sostituire la scaletta corrente con “%@”?", n)) { engine.send(["a": "pl_load", "name": n]) } } } }.disabled(s.saved.isEmpty)
                    Menu(tr("Elimina una scena salvata")) { ForEach(s.saved, id: \.self) { n in Button(n) { confirm(trf("Eliminare la scena salvata “%@”?", n)) { engine.send(["a": "pl_delete", "name": n]) } } } }.disabled(s.saved.isEmpty)
                    Divider()
                    Button(tr("Importa una playlist .m3u…")) { if let p = pickFiles(types: ["m3u", "m3u8"], multiple: false, prompt: tr("Scegli una scaletta (.m3u)")).first { engine.send(["a": "pl_import", "path": p]) } }
                    Button(tr("Svuota la scaletta")) { confirm(tr("Svuotare la scaletta?")) { engine.send(["a": "clear"]) } }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 28)
            }.padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if s.items.isEmpty {
                VStack(spacing: 8) { Image(systemName: "film.stack").font(.system(size: 30)).foregroundStyle(.tertiary); Text(tr("Scaletta vuota")).foregroundStyle(.secondary)
                    Text(tr("Aggiungi film con il pulsante + qui sotto, oppure trascinali qui dal Finder.")).font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.accentColor.opacity(dropTarget ? 0.8 : 0), style: StrokeStyle(lineWidth: 2, dash: [6])).padding(8))
                    .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in fileURLs(from: providers) { engine.send(["a": "add", "paths": $0]) }; return true }
            } else {
                GeometryReader { geo in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(s.items.enumerated()), id: \.offset) { i, it in
                                ItemRow(engine: engine, i: i, it: it, gear: $gear,
                                        onGrip: { dy in
                                            if dragFrom != i { dragHome = rowFrames[i]?.midY ?? 0 }
                                            dragFrom = i; dragDY = dy; dragTo = dropRow(i, dy) },
                                        onGripEnd: { dy in
                                            if dragFrom != i { dragHome = rowFrames[i]?.midY ?? 0 }
                                            let to = dropRow(i, dy)
                                            if to != i {
                                                if engine.selection.contains(i) && engine.selection.count > 1 {   // trascinando un elemento selezionato si sposta tutto il blocco
                                                    let ch = engine.selection
                                                    if let order = blockOrder(count: s.items.count, chosen: ch, to: to, after: to > i) {
                                                        engine.send(["a": "reordermany", "from": ch.sorted(), "to": to, "after": to > i])
                                                        engine.selection = Set(order.enumerated().filter { ch.contains($0.element) }.map { $0.offset })
                                                    }
                                                } else { engine.send(["a": "reorder", "from": i, "to": to]); engine.selection = [] }
                                            }
                                            dragFrom = nil; dragTo = nil; dragDY = 0 })
                                    .background(GeometryReader { g in Color.clear.preference(key: RowFramesKey.self, value: [i: g.frame(in: .named("scaletta"))]) })
                                    .opacity(dragFrom == i || (dragFrom != nil && engine.selection.count > 1 && engine.selection.contains(i) && engine.selection.contains(dragFrom!)) ? 0.55 : 1).offset(y: dragFrom == i ? dragDY : 0).zIndex(dragFrom == i ? 1 : 0)
                                    .overlay(alignment: dragFrom != nil && (dragTo ?? 0) > (dragFrom ?? 0) ? .bottom : .top) {   // dove cadrà
                                        if let f = dragFrom, dragTo == i, f != i { Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 6) }
                                        else if fileAt == i { Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 6) } }
                            }
                            Color.clear.frame(height: 36).overlay(alignment: .top) { if fileAt == s.items.count { Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 6) } }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(minHeight: geo.size.height, alignment: .top)
                        .coordinateSpace(name: "scaletta")
                        .onPreferenceChange(RowFramesKey.self) { rowFrames = $0 }
                        .contentShape(Rectangle())
                        .onTapGesture { engine.selection = [] }
                        .onDrop(of: [.fileURL], delegate: FinderDrop(engine: engine, insertion: { insertionIndex(at: $0, frames: rowFrames, count: s.items.count) }, at: $fileAt))
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                Menu {
                    Button(tr("Film (mp4, avi, mkv, mov)…")) { let p = pickFiles(prompt: tr("Aggiungi film (mp4, avi, mkv, mov)")); if !p.isEmpty { engine.send(["a": "add", "paths": p]) } }
                    Button(tr("Immagini…")) { let p = pickFiles(types: IMAGE_EXT.sorted(), prompt: tr("Aggiungi immagini")); if !p.isEmpty { engine.send(["a": "add", "paths": p]) } }
                    Button(tr("Tutti i film di una cartella…")) { let p = pickFiles(folders: true, multiple: false, prompt: tr("Aggiungi tutti i film di una cartella")); if !p.isEmpty { engine.send(["a": "add", "paths": p]) } }
                    Button(tr("DCP (cartella)…")) { let p = pickFiles(folders: true, multiple: false, prompt: tr("Scegli la cartella del DCP")); if !p.isEmpty { engine.send(["a": "add", "paths": p]) } }
                    Button(tr("Tutta la libreria")) { engine.send(["a": "addlib"]) }
                    Divider()
                    Button(tr("Nero (secondi)…")) { showBlack = true }
                    Button(tr("Intervallo con conto alla rovescia…")) { showPause = true }
                } label: { Label(tr("Aggiungi"), systemImage: "plus") }.menuStyle(.borderlessButton).fixedSize()
                Button { showPause = true } label: {
                    Label(tr("Intervallo"), systemImage: "cup.and.saucer")
                }.controlSize(.small)
                Spacer()
                Text(trf("%d elementi", s.items.count)).font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 14).padding(.vertical, 8)
        }
        .onAppear { nameText = s.name }.onChange(of: s.name) { if !nameFocus { nameText = $0 } }
        .popover(isPresented: $showBlack, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) { Text(tr("Aggiungi un nero")).font(.headline)
                HStack { TextField("5", text: $bsec).textFieldStyle(.roundedBorder).frame(width: 60); Text("secondi") }
                Text(tr("Schermo nero tra due elementi, senza scritte.")).font(.caption).foregroundStyle(.secondary)
                HStack { Spacer(); Button(tr("Aggiungi")) { engine.send(["a": "addblack", "secs": Double(bsec.replacingOccurrences(of: ",", with: ".")) ?? 5]); showBlack = false }.keyboardShortcut(.defaultAction) } }.padding(14).frame(width: 260)
        }
        .popover(isPresented: $showPause, arrowEdge: .bottom) {
            BreakEditor(engine: engine, presented: $showPause)
        }
    }
    func confirmIf(_ c: Bool, _ m: String, _ a: @escaping () -> Void) { if c { confirm(m, a) } else { a() } }
}

struct BreakEditor: View {
    @ObservedObject var engine: Engine
    @Binding var presented: Bool
    @State private var minutes = "10"
    @State private var title = tr("Intervallo")
    @State private var inside = false
    @State private var position = ""

    private func seconds(_ input: String) -> Double? {
        guard let value = Double(input.replacingOccurrences(of: ",", with: ".")),
              value.isFinite, value * 60 >= 1, value <= 1440 else { return nil }
        return value * 60
    }
    private var film: Int? {
        let s = engine.snap
        let i = engine.selection.min() ?? s.idx
        return s.items.indices.contains(i) && s.items[i].kind == "film" ? i : nil
    }
    var body: some View {
        let s = engine.snap
        let duration = seconds(minutes)
        let at = seconds(position)
        let playing = film == s.idx && s.mode == "playing"
        let valid = !inside || (film != nil && at != nil && (!playing ||
            ((at ?? 0) > s.time && (s.dur <= 0 || (at ?? 0) < s.dur))))
        VStack(alignment: .leading, spacing: 12) {
            Label(tr("Aggiungi un intervallo"), systemImage: "cup.and.saucer").font(.headline)
            if let i = film {
                Picker("", selection: $inside) {
                    Text(tr("Fine scaletta")).tag(false)
                    Text(tr("Durante il film")).tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                if inside {
                    Text(s.items[i].label).lineLimit(1).font(.callout.bold())
                    HStack {
                        Text(tr("Intervallo a (min)"))
                        TextField("45", text: $position).frame(width: 65)
                        if playing && s.dur > 0 && s.time < s.dur / 2 {
                            Button(tr("A metà")) { position = String(format: "%.2f", s.dur / 120) }
                        }
                    }
                    if !valid && !position.isEmpty { Text(tr("Scegli un minuto valido ancora da proiettare.")).font(.caption).foregroundStyle(.orange) }
                    if (s.items[i].split ?? 0) > 0 { Text(tr("Sostituirà l’intervallo già impostato.")).foregroundStyle(.orange).font(.caption) }
                }
            }
            HStack {
                ForEach([5, 10, 15, 20], id: \.self) { m in
                    Button { minutes = String(m) } label: {
                        Text("\(m) min").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(duration == Double(m * 60) ? Color.accentColor : Color.secondary)
                }
            }
            HStack {
                Text(tr("Durata (min)"))
                TextField("10", text: $minutes).frame(width: 65)
                Spacer()
                if let duration { Text(fmt(duration)).monospacedDigit().foregroundStyle(.secondary) }
            }
            TextField(tr("Testo sullo schermo"), text: $title)
            Text(tr("Sullo schermo della sala compaiono il testo e il tempo che manca.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(tr("Annulla")) { presented = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(inside ? tr("Salva") : tr("Aggiungi")) {
                    guard let duration, valid else { return }
                    var command: [String: Any] = ["a": "addpause", "secs": duration, "text": title]
                    if inside, let i = film, let at {
                        command["a"] = "setitem"; command["i"] = i; command["split"] = at
                    }
                    engine.send(command)
                    presented = false
                }.keyboardShortcut(.defaultAction).disabled(duration == nil || !valid)
            }
        }.textFieldStyle(.roundedBorder).padding(16).frame(width: 350)
    }
}

struct ItemRow: View {
    @EnvironmentObject var plan: ShowPlan
    var clip: ClipDetails? { guard let paths = s.paths, paths.indices.contains(i) else { return nil }; return plan.clips[paths[i]] }
    @ObservedObject var engine: Engine
    let i: Int; let it: ItemState; @Binding var gear: Int?
    var onGrip: (CGFloat) -> Void = { _ in }; var onGripEnd: (CGFloat) -> Void = { _ in }   // riordino: spostamento verso il basso in punti
    var s: Snap { engine.snap }
    @State private var hover = false
    var body: some View {
        let cur = (s.mode == "playing" || s.mode == "wait") && s.idx == i, nxt = (s.mode == "gap" && s.next == i) || (s.mode == "idle" && s.sel == i)
        let chosen = engine.selection.contains(i), multi = chosen && engine.selection.count > 1
        HStack(spacing: 10) {
            ZStack {
                GripHandle(onMove: onGrip, onEnd: onGripEnd)
                Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary.opacity(hover ? 0.9 : 0.35)).allowsHitTesting(false)
            }.frame(width: 14, height: 30).help(tr("Trascina per cambiare l'ordine"))
            Button { play() } label: {
                ZStack {
                    if let image = clip?.image, !cur && !hover {
                        Image(nsImage:image).resizable().scaledToFill().frame(width:44,height:32).clipShape(RoundedRectangle(cornerRadius:5))
                    } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(cur ? cueRed : Color.primary.opacity(0.10)).frame(width: 30, height: 30)
                    Image(systemName: cur ? "waveform" : (hover ? "play.fill" : icon)).font(.system(size: 12, weight: .semibold)).foregroundStyle(cur ? .white : .secondary) } }
            }.buttonStyle(.plain).help(tr("Avvia"))
            VStack(alignment: .leading, spacing: 1) {
                Text(it.label).font(.system(size: 13, weight: .medium)).strikethrough(!it.ok).foregroundStyle(it.ok ? Color.primary : .red).lineLimit(1)
                HStack(spacing:5) {
                    if let range = plan.times[i] { Text(range).foregroundStyle(.teal) }
                    if let clip {
                        if let duration = clip.duration { Text(fmt(duration)) }
                        if !clip.audio.isEmpty { Text(clip.audio) }
                        if clip.subtitles { Image(systemName:"captions.bubble") }
                    }
                    if !it.ok { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.red) }
                }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                if !caption.isEmpty { Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            if it.custom == true { IconButton(symbol: "arrow.counterclockwise", help: tr("Ripristina le impostazioni di questo file"), size: 14, tint: cueRed) { engine.resetFileSettings(i) } }
            if it.loop != 0 { Image(systemName: "repeat").font(.system(size: 11)).foregroundStyle(.secondary).help(it.loop < 0 ? tr("Si ripete all'infinito") : trf("Si ripete %d volte", it.loop)) }
            IconButton(symbol: "slider.horizontal.3", help: tr("Impostazioni di questo elemento")) { gear = gear == i ? nil : i }
                .popover(isPresented: Binding(get: { gear == i }, set: { if !$0 && gear == i { gear = nil } }), arrowEdge: .trailing) { ItemSettings(engine: engine, i: i, it: it).frame(width: 340) }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(chosen ? Color.accentColor.opacity(0.20) : cur ? cueRed.opacity(0.10) : (hover ? Color.primary.opacity(0.05) : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(chosen ? Color.accentColor.opacity(0.75) : nxt ? Color.orange.opacity(0.7) : .clear, lineWidth: 1.2))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { play() }
        .onTapGesture { let m = NSEvent.modifierFlags; engine.tapSelect(i, command: m.contains(.command), shift: m.contains(.shift)) }
        .contextMenu {
            if !chosen { Button(tr("Seleziona")) { engine.tapSelect(i, command: false, shift: false) } }
            Button(tr("Avvia")) { play() }; Button(tr("Impostazioni…")) { gear = i }
            if it.custom == true { Button(tr("Ripristina le impostazioni di questo file")) { engine.resetFileSettings(i) } }
            Divider()
            if multi {
                Button(tr("Sposta su")) { engine.moveSelection(-1) }; Button(tr("Sposta giù")) { engine.moveSelection(1) }
                Button(tr("Seleziona tutto")) { engine.selectAll() }
                Divider(); Button(trf("Rimuovi %d elementi dalla scaletta", engine.selection.count)) { engine.removeSelected() }
            } else {
                Button(tr("Sposta su")) { engine.send(["a": "move", "i": i, "d": -1]); engine.selection = [] }.disabled(i == 0)
                Button(tr("Sposta giù")) { engine.send(["a": "move", "i": i, "d": 1]); engine.selection = [] }.disabled(i == s.items.count - 1)
                Button(tr("Seleziona tutto")) { engine.selectAll() }
                Divider(); Button(tr("Rimuovi dalla scaletta")) { engine.removeSelected(or: i) }
            }
        }
    }
    var icon: String { it.kind == "pausa" ? "cup.and.saucer" : it.kind == "nero" ? "moon.zzz" : it.kind == "immagine" ? "photo" : "film" }
    var caption: String {
        var p: [String] = []
        if it.kind == "pausa" || it.kind == "nero" { p.append(fmt(it.secs)) }
        if it.kind == "immagine" { p.append(it.secs > 0 ? fmt(it.secs) : tr("fino ad avanti")) }
        if let a = it.pre { p.append(trf("nero prima %d″", Int(a))) }
        if let a = it.post { p.append(trf("nero dopo %d″", Int(a))) }
        if !it.alang.isEmpty || !it.slang.isEmpty { p.append((it.alang.isEmpty ? "—" : it.alang) + " → " + (it.slang.isEmpty ? "—" : it.slang)) }
        if let m = it.submode { p.append(["file": tr("sott. del file"), "none": tr("senza sott."), "forced": tr("sott. forzati"), "full": tr("sott. completi")][m] ?? "") }
        if it.name.hasSuffix(".dcp") { p.append("DCP") }
        if let v = it.vol { p.append(trf("vol %d%%", Int(v))) }
        if let m = it.memo, !m.isEmpty { p.append(m) }
        return p.joined(separator: " · ")
    }
    func play() { if s.mode == "idle" { engine.send(["a": "play", "i": i]) } else { confirm(tr("Cambiare? Quello in corso si interrompe.")) { engine.send(["a": "play", "i": i]) } } }
}

/// Sfondo (immagine o video in loop) e preset di un intervallo.
struct BgControls: View {
    @ObservedObject var engine: Engine
    let i: Int; let it: ItemState
    @State private var presetName = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { FieldLabel(tr("Sfondo"))
                Text((it.bg ?? "").isEmpty ? tr("nero") : ((it.bg ?? "") as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button(tr("Scegli…")) { if let p = pickFiles(types: IMAGE_EXT.sorted() + ["mp4", "mov", "mkv", "m4v"], multiple: false, prompt: tr("Immagine o video per lo sfondo dell'intervallo")).first { engine.sendItem(i, ["bg": p]) } }.controlSize(.small)
                if !(it.bg ?? "").isEmpty { Button(tr("Togli")) { engine.sendItem(i, ["bg": ""]) }.controlSize(.small) } }
            if !(it.bg ?? "").isEmpty { Toggle(tr("Audio dello sfondo"), isOn: Binding(get: { it.bgaudio ?? false }, set: { engine.sendItem(i, ["bgaudio": $0]) })).toggleStyle(.switch).controlSize(.small) }
            HStack { FieldLabel(tr("Preset"))
                Menu(tr("Applica…")) {
                    ForEach(engine.snap.presets, id: \.name) { p in Button(p.name) { engine.send(["a": "preset_apply", "i": i, "name": p.name]) } }
                    if engine.snap.presets.isEmpty { Text(tr("Nessun preset salvato")) }
                    if !engine.snap.presets.isEmpty { Divider(); Menu(tr("Elimina")) { ForEach(engine.snap.presets, id: \.name) { p in Button(p.name) { engine.send(["a": "preset_delete", "name": p.name]) } } } }
                }.controlSize(.small).fixedSize() }
            HStack { TextField(tr("Nome del preset"), text: $presetName).textFieldStyle(.roundedBorder)
                Button(tr("Salva")) { engine.send(["a": "preset_save", "i": i, "name": presetName]); presetName = "" }.controlSize(.small).disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty) }
            Text(tr("Un preset ricorda sfondo, testo e durata e vale per tutte le scalette.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Barra con ciò che il file ricorda e il tasto per ripristinarlo: nel riquadro dell'elemento e nelle schede Audio e Sottotitoli.
struct FileResetBar: View {
    @ObservedObject var engine: Engine
    let i: Int; let it: ItemState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(it.custom == true ? ((it.memo ?? "").isEmpty ? tr("Questo file ha impostazioni proprie") : it.memo!) : tr("Nessuna impostazione specifica per questo file")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Button { engine.resetFileSettings(i) } label: { Label(tr("Ripristina impostazioni del file"), systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.red).disabled(it.custom != true)
        }
    }
}

/// Impostazioni di un singolo elemento (riquadro a comparsa, niente accordion).
struct ItemSettings: View {
    @ObservedObject var engine: Engine
    let i: Int; let it: ItemState
    var s: Snap { engine.snap }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(it.label).font(.headline).lineLimit(1)
            if engine.selection.contains(i) && engine.selection.count > 1 { Text(trf("Le modifiche valgono per i %d elementi selezionati", engine.selection.count)).font(.caption).foregroundStyle(Color.accentColor) }
            if it.kind == "pausa" || it.kind == "nero" {
                if it.kind == "pausa" { TextRow(label: tr("Testo"), value: it.text, placeholder: tr("Intervallo")) { engine.sendItem(i, ["text": $0]) } }
                OptField(label: tr("Durata (s)"), value: it.secs, placeholder: "") { engine.sendItem(i, ["secs": $0]) }
                if it.kind == "pausa" { BgControls(engine: engine, i: i, it: it) }
            } else if it.kind == "immagine" {
                OptField(label: tr("Durata (s)"), value: it.secs, placeholder: "10") { engine.sendItem(i, ["secs": Double($0.replacingOccurrences(of: ",", with: ".")) ?? 10]) }
                Text(tr("Con 0 l’immagine resta sullo schermo finché non vai avanti.")).font(.caption).foregroundStyle(.secondary)
                OptField(label: tr("Nero prima (s)"), value: it.pre, placeholder: n(s.defpre)) { engine.sendItem(i, ["pre": $0]) }
                OptField(label: tr("Nero dopo (s)"), value: it.post, placeholder: n(s.defpost)) { engine.sendItem(i, ["post": $0]) }
            } else {
                FileResetBar(engine: engine, i: i, it: it)
                Group {
                    OptField(label: tr("Nero prima (s)"), value: it.pre, placeholder: n(s.defpre)) { engine.sendItem(i, ["pre": $0]) }
                    OptField(label: tr("Nero dopo (s)"), value: it.post, placeholder: n(s.defpost)) { engine.sendItem(i, ["post": $0]) }
                    OptField(label: "Volume %", value: it.vol, placeholder: "invariato") { engine.sendItem(i, ["vol": $0]) }
                }
                Divider()
                TextRow(label: tr("Audio (lingua)"), value: it.alang, placeholder: "ita,it") { engine.sendItem(i, ["alang": $0]) }
                TextRow(label: tr("Sott. (lingua)"), value: it.slang, placeholder: tr("es. ita")) { engine.sendItem(i, ["slang": $0]) }
                HStack { FieldLabel(tr("Sottotitoli"))
                    Picker("", selection: Binding(get: { it.submode ?? "" }, set: { engine.sendItem(i, ["submode": $0]) })) {
                        Text(tr("Come la scena")).tag(""); Text(tr("Come nel file")).tag("file"); Text(tr("Nessuno")).tag("none"); Text(tr("Solo forzati")).tag("forced"); Text(tr("Completi")).tag("full") }.labelsHidden() }
                Text(tr("Lingue: codici a 3 lettere separati da virgola (ita, eng, fre…). Se il film è in corso, la modifica vale subito.")).font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack { FieldLabel(tr("Ripetizione"))
                    Picker("", selection: Binding(get: { it.loop < 0 ? -1 : it.loop == 0 ? 0 : 1 }, set: { engine.sendItem(i, ["loop": $0 == 1 ? 1 : $0]) })) {
                        Text(tr("Nessuna")).tag(0); Text(tr("Infinita")).tag(-1); Text(tr("Un numero di volte")).tag(1) }.labelsHidden() }
                if it.loop > 0 { OptField(label: tr("Volte in più"), value: Double(it.loop), placeholder: "1") { engine.sendItem(i, ["loop": Double($0) ?? 1]) } }
                Divider()
                OptField(label: tr("Intervallo a (min)"), value: (it.split ?? 0) > 0 ? (it.split! / 6).rounded() / 10 : nil, placeholder: tr("nessuno")) { engine.sendItem(i, ["split": (Double($0.replacingOccurrences(of: ",", with: ".")) ?? 0) * 60]) }
                if (it.split ?? 0) > 0 {
                    OptField(label: tr("Durata (min)"), value: it.secs / 60, placeholder: "10") { engine.sendItem(i, ["secs": max(1, Double($0.replacingOccurrences(of: ",", with: ".")) ?? 10) * 60]) }
                    TextRow(label: tr("Testo"), value: it.text, placeholder: tr("Intervallo")) { engine.sendItem(i, ["text": $0]) }
                    BgControls(engine: engine, i: i, it: it)
                }
                Text(tr("Il film si ferma al minuto indicato, la sala mostra testo e conto alla rovescia, poi riparte da lì.")).font(.caption).foregroundStyle(.secondary)
                Text(tr("Un film in ripetizione continua finché non togli “Ripeti” dai controlli; poi la scaletta prosegue.")).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14)
    }
    func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
}

// MARK: monitor e trasporto
struct MonitorPanel: View {
    @StateObject private var reader = PeakReader()
    @AppStorage("timelineLock") private var locked = false
    func navigate(_ action: String) {
        if s.mode == "idle" { engine.send(["a":action]) }
        else { confirm(tr("Cambiare? Quello in corso si interrompe.")) { engine.send(["a":action]) } }
    }
    func step(_ back: Bool) -> some View {
        Button { engine.send(["a":back ? "frameback" : "frame"]) } label: {
            Image(systemName:back ? "backward.frame.fill" : "forward.frame.fill").font(.system(size:18)).frame(width:34,height:34).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
        }.disabled(locked || s.mode != "playing").help(back ? tr("Fotogramma precedente (,)") : tr("Fotogramma successivo (.)"))
    }
    @ObservedObject var engine: Engine
    @ObservedObject var live: LivePreview
    var s: Snap { engine.snap }
    @AppStorage("preview") private var on = true
    let clean = ProcessInfo.processInfo.environment["DOLLY_CLEAN"] != nil   // solo per gli screenshot del sito
    var body: some View {
        VStack(spacing: 8) {
            monitor
            AudioOverview(snapshot: s, binary: engine.playerBinary, reader:reader)
            timecode
            FilmTimeline(engine:engine,reader:reader).zIndex(2)
            transport
            Spacer(minLength: 0)
        }.padding(12).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.underPageBackgroundColor))
    }
    var monitor: some View {
        ZStack {
            Rectangle().fill(.black)
            if on && live.status == .live && !clean { LiveLayerView(layer: live.layer) }   // (con DOLLY_CLEAN, solo screenshot: sempre l'immagine del motore)
            else if on, s.mode == "playing" || s.showingImage, let im = engine.previewImage { Image(nsImage: im).resizable().scaledToFit() }
            else if s.mode == "wait" { Text(s.items.indices.contains(s.idx) && s.items[s.idx].kind == "pausa" ? (s.items[s.idx].text + "\n" + fmt(s.left)) : "").multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.75)).font(.title2) }
            else { Text(s.mode == "playing" ? (on ? tr("Anteprima in arrivo…") : tr("Anteprima spenta")) : tr("NERO")).font(.system(size: 13, weight: .medium)).tracking(2).foregroundStyle(.white.opacity(0.35)) }
            VStack { HStack {
                Text(badge).font(.system(size: 10, weight: .bold)).tracking(1).padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(badgeColor)).foregroundStyle(.white)
                Spacer()
                if s.b("mute") { Text(tr("Muto")).bold().foregroundStyle(.orange).padding(4).background(.black) }
                if s.faded == true || (!s.video.isEmpty && !s.video.contains { $0.sel }) { Text(tr("NERO")).bold().foregroundStyle(.orange).padding(4).background(.black) }
                if on && !clean && s.mode == "playing" {
                    if live.status == .live {
                        Text(s.pause || live.fps == 0 ? "LIVE" : "LIVE · \(live.fps) fps")
                            .font(.caption.monospacedDigit()).foregroundStyle(.white)
                            .padding(5).background(.black.opacity(0.65), in: Capsule())
                            .help(tr("Fotogrammi inviati al monitor nell’ultimo secondo"))
                    } else if live.status == .failed {
                        Button(tr("1 fps · Riprova")) { live.retry() }.controlSize(.small).help(live.failure)
                    } else {
                        Text(live.status == .starting ? tr("Anteprima in arrivo…") : note)
                            .font(.caption).foregroundStyle(.white).padding(5).background(.black.opacity(0.65), in: Capsule())
                    }
                }
            }; Spacer() }.padding(10)
        }
        .aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
        .overlay(alignment: .bottomTrailing) { if on && live.status == .noPermission && !clean { permissionHint.padding(10) } }
        .contextMenu { Toggle(tr("Anteprima attiva"), isOn: $on) }
    }
    var badge: String { s.mode == "playing" || s.showingImage ? tr("PROIETTORE") : s.mode == "wait" ? tr("INTERVALLO") : tr("NERO") }
    var badgeColor: Color { s.mode == "playing" ? cueRed.opacity(0.9) : Color.white.opacity(0.18) }
    var note: String { live.status == .noPermission ? tr("Anteprima base · 1 fps") : tr("anteprima a scatti") }
    var permissionHint: some View {
        Button { live.requestPermission() } label: { Label(tr("Attiva anteprima fluida"), systemImage: "play.rectangle.on.rectangle") }.buttonStyle(.borderedProminent).controlSize(.small)
            .help(tr("Dolly Projector mostra la finestra del proiettore con la Registrazione schermo di macOS. Consenti Dolly Projector in Impostazioni → Privacy e sicurezza → Registrazione schermo e riapri l'app."))
    }
    var timecode: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if s.mode == "gap" || s.mode == "wait" {
                Text(s.showingImage && s.left <= 0 ? "∞" : fmt(s.left)).font(.system(size: 30, weight: .medium, design: .monospaced)).foregroundStyle(.orange)
                Text(s.mode == "gap" ? trf("nero prima di “%@”", s.items.indices.contains(s.next) ? s.items[s.next].label : "") : s.showingImage ? (s.left > 0 ? tr("immagine") : tr("immagine fino ad avanti")) : tr("intervallo")).foregroundStyle(.secondary)
            } else {
                Text(tc(s.time) + String(format:".%03d",Int(s.time*1000)%1000)).font(.system(size: 25, weight: .medium, design: .monospaced))
                Text("−\(tc(max(0, s.dur - s.time)))").font(.system(size: 14, design: .monospaced)).foregroundStyle(.secondary)
                Text("/ \(tc(s.dur))").font(.system(size: 14, design: .monospaced)).foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }
    var transport: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                Button { navigate("prev") } label: { Image(systemName: "backward.end.fill").font(.system(size: 17)) }.help(tr("Inizio del film / precedente"))
                if s.mode == "playing" { step(true) }
                Button { engine.send(["a": "toggle"]) } label: {
                    Image(systemName: s.mode == "playing" && !s.pause ? "pause.fill" : "play.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white).frame(width: 54, height: 54).background(Circle().fill(Color.accentColor))
                }.help(tr("Avvia / pausa (spazio)"))
                if s.mode == "playing" { step(false) }
                Button { navigate("next") } label: { Image(systemName: "forward.end.fill").font(.system(size: 17)) }.help(tr("Successivo"))
                Button { confirm(tr("Fermare e tornare allo schermo nero?")) { engine.send(["a": "stop"]) } } label: { Image(systemName: "stop.fill").font(.system(size: 15)) }.help(tr("Ferma e schermo nero"))
                if s.mode == "gap" || s.mode == "wait" { Button { if locked { confirm(tr("Cambiare? Quello in corso si interrompe.")) { engine.send(["a":"skipgap"]) } } else { engine.send(["a":"skipgap"]) } } label: { Label(tr("Salta"), systemImage: "forward.fill") }.buttonStyle(.bordered) }
                if s.mode == "wait" && !(s.showingImage && s.left <= 0) { Button { engine.send(["a": "extend", "v": 60]) } label: { Label(tr("+1 min"), systemImage: "plus") }.buttonStyle(.bordered) }
            }.buttonStyle(.plain)
            HStack(spacing: 8) {
                PillToggle(symbol: "repeat", label: tr("Ripeti"), isOn: Binding(get: { let v = s.s("loop-file"); return !v.isEmpty && v != "no" }, set: { engine.send(["a": "set", "p": "loop-file", "v": $0 ? "inf" : "no"]) }), help: tr("Il film in corso ricomincia da capo; togli per proseguire con la scaletta"))
                PillToggle(symbol: "eye.slash", label: tr("Nero immediato"), isOn: Binding(get: { s.video.count > 0 && !s.video.contains { $0.sel } }, set: { engine.send(["a": "vid", "v": $0 ? "no" : "auto"]) }), help: tr("Toglie l’immagine, l’audio continua"))
                PillToggle(symbol: "speaker.slash", label: tr("Muto"), isOn: Binding(get: { s.b("mute") }, set: { engine.send(["a": "set", "p": "mute", "v": $0]) }))
                Spacer()
                Button(s.faded == true ? tr("Ripristina") : tr("Dissolvenza")) { engine.send(["a":"fade"]) }
                    .disabled(s.mode != "playing").controlSize(.small)
            }
            HStack {
                Image(systemName: s.b("mute") ? "speaker.slash.fill" : "speaker.wave.2.fill").foregroundStyle(s.b("mute") ? Color.orange : .secondary)
                VolumeSlider(engine: engine).disabled(s.faded == true)
            }
        }
    }
}
struct VolumeSlider: View {
    @ObservedObject var engine: Engine
    var value: Double { engine.snap.d("volume", 100) }
    func change(_ v: Double) {
        engine.send(["a": "set", "p": "volume", "v": min(130, max(0, v))])
    }
    func step(_ delta: Double) -> some View {
        Button { change(value + delta) } label: {
            Image(systemName: delta < 0 ? "minus" : "plus").frame(width: 22, height: 20)
        }.disabled(delta < 0 ? value <= 0 : value >= 130)
        .help(delta < 0 ? tr("Abbassa volume") : tr("Alza volume"))
    }
    var body: some View {
        HStack(spacing: 8) {
            step(-1)
            DollySlider(value: Binding(get: { value }, set: change), range: 0...130, step: 1) { _ in }
            step(1)
            Text("\(Int(value.rounded()))%").font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(value > 100 ? Color.orange : .primary).frame(width: 46, alignment: .trailing)
        }
    }
}

// MARK: pannello destro a schede
struct Inspector: View {
    @ObservedObject var engine: Engine
    @State private var tab = Int(ProcessInfo.processInfo.environment["DOLLY_TAB"] ?? "") ?? 0   // (DOLLY_TAB serve solo per gli screenshot di verifica)
    let tabs: [(String, String)] = [("slider.horizontal.3", tr("Scena")), ("speaker.wave.2", tr("Audio")), ("captions.bubble", tr("Sottotitoli")), ("camera.filters", tr("Immagine")), ("ellipsis.circle", tr("Altro"))]
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { i, t in
                    Button { tab = i } label: {
                        VStack(spacing: 3) { Image(systemName: t.0).font(.system(size: 15)); Text(t.1).font(.system(size: 10, weight: .medium)) }
                            .frame(maxWidth: .infinity).padding(.vertical, 7).foregroundStyle(tab == i ? Color.accentColor : .secondary)
                            .contentShape(Rectangle())
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tab == i ? Color.accentColor.opacity(0.12) : .clear))
                    }.buttonStyle(.plain)
                }
            }.padding(8)
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    switch tab {
                    case 0: SceneTab(engine: engine)
                    case 1: AudioTab(engine: engine)
                    case 2: SubsTab(engine: engine)
                    case 3: ImageTab(engine: engine)
                    default: MoreTab(engine: engine)
                    }
                }.padding(12)
            }
        }
    }
}

struct SceneTab: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    @State private var libOpen = false
    var body: some View {
        Card(title: tr("Nero e avanzamento"), symbol: "moon.zzz") {
            OptField(label: tr("Nero iniziale (s)"), value: s.defpre, placeholder: "0") { engine.send(["a": "defaults", "defpre": Double($0) ?? 0]) }
            OptField(label: tr("Nero finale (s)"), value: s.defpost, placeholder: "0") { engine.send(["a": "defaults", "defpost": Double($0) ?? 0]) }
            Text(tr("Ogni elemento può avere il suo valore (icona delle impostazioni nella scaletta). Tra due elementi il nero è: finale del primo + iniziale del secondo.")).font(.caption).foregroundStyle(.secondary)
            Toggle(tr("Avanza automaticamente"), isOn: Binding(get: { s.auto }, set: { engine.send(["a": "defaults", "auto": $0]) })).toggleStyle(.switch)
            Toggle(tr("Ripeti la scaletta"), isOn: Binding(get: { s.loop }, set: { engine.send(["a": "defaults", "loop": $0]) })).toggleStyle(.switch)
        }
        Card(title: tr("Sottotitoli della scena"), symbol: "captions.bubble") {
            Picker("", selection: Binding(get: { s.defsub }, set: { engine.send(["a": "defaults", "defsub": $0]) })) {
                Text(tr("Come nel file")).tag("file"); Text(tr("Nessuno")).tag("none"); Text(tr("Solo forzati")).tag("forced"); Text(tr("Completi")).tag("full") }.pickerStyle(.segmented).labelsHidden()
            Text(["file": tr("Si accende la traccia che il file indica come predefinita."), "none": tr("Nessun sottotitolo, a meno che un film non ne chieda."), "forced": tr("Solo i sottotitoli “forzati”: le traduzioni dei dialoghi stranieri."), "full": tr("Sottotitoli completi nella lingua dell’audio.")][s.defsub] ?? "")
                .font(.caption).foregroundStyle(.secondary)
        }
        Card(title: tr("Cartella dei film"), symbol: "folder") {
            HStack { Text(s.folder.isEmpty ? tr("Nessuna cartella") : (s.folder as NSString).lastPathComponent).foregroundStyle(s.folder.isEmpty ? .secondary : .primary).lineLimit(1); Spacer(); Button(s.folder.isEmpty ? tr("Scegli…") : tr("Cambia…")) { appDelegate.changeFolder() }.help(tr("La scaletta riparte dai film della nuova cartella")) }
            Button(libOpen ? tr("Nascondi l'elenco") : tr("Mostra l'elenco dei film")) { libOpen.toggle() }.buttonStyle(.link)
            if libOpen {
                ForEach(Array(s.lib.enumerated()), id: \.offset) { i, n in HStack { Text(n.noExt).lineLimit(1).font(.callout); Spacer(); IconButton(symbol: "plus.circle", help: tr("Aggiungi alla scaletta")) { engine.send(["a": "addlib", "i": i]) } } }
            }
        }
    }
}

struct AudioTab: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    var body: some View {
        if s.mode == "playing", s.items.indices.contains(s.idx), s.items[s.idx].kind == "film" { Card(title: s.items[s.idx].label, symbol: "film") { FileResetBar(engine: engine, i: s.idx, it: s.items[s.idx]) } }
        Card(title: tr("Uscita e tracce"), symbol: "speaker.wave.2") {
            HStack { FieldLabel(tr("Uscita"))
                Picker("", selection: Binding(get: { s.s("audio-device") }, set: { engine.send(["a": "set", "p": "audio-device", "v": $0]) })) { ForEach(s.adevs, id: \.id) { Text($0.t).tag($0.id) } }.labelsHidden() }
            HStack { FieldLabel(tr("Traccia"))
                Picker("", selection: Binding(get: { s.audio.first { $0.sel }?.id ?? 0 }, set: { engine.send(["a": "aid", "v": $0]) })) { ForEach(s.audio) { Text($0.t).tag($0.id) } }.labelsHidden().disabled(s.audio.isEmpty) }
            HStack { FieldLabel(tr("Canali"))
                Picker("", selection: Binding(get: { s.s("audio-channels").isEmpty ? "auto-safe" : s.s("audio-channels") }, set: { engine.send(["a": "set", "p": "audio-channels", "v": $0]) })) {
                    Text(tr("Originali")).tag("auto-safe"); Text(tr("Stereo (mix)")).tag("stereo"); Text(tr("Mono")).tag("mono"); Text("5.1").tag("5.1") }.labelsHidden() }
            PropSlider(engine: engine, prop: "audio-delay", label: tr("Sincronia"), range: -5...5, step: 0.05, reset: 0, fmtv: { String(format: "%.2f s", $0) })
        }
    }
}

struct SubsTab: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    var body: some View {
        if s.mode == "playing", s.items.indices.contains(s.idx), s.items[s.idx].kind == "film" { Card(title: s.items[s.idx].label, symbol: "film") { FileResetBar(engine: engine, i: s.idx, it: s.items[s.idx]) } }
        Card(title: tr("Traccia"), symbol: "captions.bubble") {
            HStack { FieldLabel(tr("Traccia"))
                Picker("", selection: Binding(get: { s.sub.first { $0.sel }?.id ?? -1 }, set: { engine.send(["a": "sid", "v": $0 < 0 ? "no" : String($0)]) })) { Text(tr("Nessuno")).tag(-1); ForEach(s.sub) { Text($0.t).tag($0.id) } }.labelsHidden() }
            PropSlider(engine: engine, prop: "sub-delay", label: tr("Ritardo"), range: -10...10, step: 0.1, reset: 0, fmtv: { String(format: "%.1f s", $0) })
            Toggle(tr("Mostra sottotitoli"), isOn: Binding(get: { s.props["sub-visibility"]?.b ?? true }, set: { engine.send(["a": "set", "p": "sub-visibility", "v": $0]) })).toggleStyle(.switch)
        }
        SubStyle(engine: engine)
    }
}

struct SubStyle: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    static let presets: [String: [String: Any]] = [
        "classic": ["sub-font": "Helvetica Neue", "sub-font-size": 42, "sub-color": "#FFFFFF", "sub-border-color": "#000000", "sub-border-size": 2.2, "sub-back-color": "#00000000", "sub-shadow-offset": 1, "sub-bold": false, "sub-italic": false, "sub-pos": 96],
        "yellow": ["sub-font": "Arial", "sub-font-size": 44, "sub-color": "#FFE000", "sub-border-color": "#000000", "sub-border-size": 3.5, "sub-back-color": "#00000000", "sub-shadow-offset": 1.5, "sub-bold": true, "sub-italic": false, "sub-pos": 96],
        "big": ["sub-font": "Helvetica Neue", "sub-font-size": 58, "sub-color": "#FFFFFF", "sub-border-color": "#000000", "sub-border-size": 4, "sub-back-color": "#80000000", "sub-shadow-offset": 0, "sub-bold": true, "sub-italic": false, "sub-pos": 94]]
    static let fonts: [String] = NSFontManager.shared.availableFontFamilies.sorted()
    func color(_ k: String, alpha: Bool) -> Binding<Color> {
        Binding(get: { Color(mpv: s.s(k).isEmpty ? "#FFFFFF" : s.s(k)) }, set: { engine.send(["a": "set", "p": k, "v": $0.mpv(withAlpha: alpha)]) })
    }
    /// La traccia in uso è un'immagine (PGS/DVD): font e colori non si possono cambiare.
    var bitmapTrack: Bool { let t = s.sub.first { $0.sel }?.t.lowercased() ?? ""; return t.contains("pgs") || t.contains("dvd_sub") || t.contains("dvb") || t.contains("xsub") }
    func swatch(_ label: String, _ key: String, alpha: Bool) -> some View {
        VStack(spacing: 5) {
            ColorPicker("", selection: color(key, alpha: alpha), supportsOpacity: alpha).labelsHidden().frame(width: 52, height: 28)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
    var body: some View {
        Card(title: tr("Stile (salvato come predefinito)"), symbol: "textformat") {
            if bitmapTrack {
                Label(tr("Questa traccia è un’immagine (PGS/DVD): font e colori non si possono cambiare, valgono solo posizione e scala."), systemImage: "info.circle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                ForEach([("classic", tr("Classico")), ("yellow", tr("Giallo")), ("big", tr("Grande"))], id: \.0) { p in
                    Button(p.1) { engine.send(["a": "setmany", "props": SubStyle.presets[p.0]!]) }.buttonStyle(.bordered).controlSize(.small) }
                Spacer()
                Button { confirm(tr("Ripristinare lo stile iniziale dei sottotitoli (font, colori, dimensione, bordo, posizione)?"), ok: tr("Ripristina")) { engine.send(["a": "resetsubstyle"]) } } label: { Label(tr("Ripristina"), systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.bordered).controlSize(.small).help(tr("Riporta tutto lo stile dei sottotitoli allo stato iniziale"))
            }
            HStack { FieldLabel(tr("Font"))
                Picker("", selection: Binding(get: { s.s("sub-font") }, set: { engine.send(["a": "set", "p": "sub-font", "v": $0]) })) {
                    if !SubStyle.fonts.contains(s.s("sub-font")) { Text(s.s("sub-font")).tag(s.s("sub-font")) }
                    ForEach(SubStyle.fonts, id: \.self) { Text($0).tag($0) } }.labelsHidden()
                Toggle(isOn: Binding(get: { s.b("sub-bold") }, set: { engine.send(["a": "set", "p": "sub-bold", "v": $0]) })) { Image(systemName: "bold") }.toggleStyle(.button).help(tr("Grassetto"))
                Toggle(isOn: Binding(get: { s.b("sub-italic") }, set: { engine.send(["a": "set", "p": "sub-italic", "v": $0]) })) { Image(systemName: "italic") }.toggleStyle(.button).help(tr("Corsivo")) }
            PropSlider(engine: engine, prop: "sub-font-size", label: tr("Dimensione"), range: 20...120, step: 1, fmtv: { "\(Int($0))" })
            HStack(alignment: .top, spacing: 0) {
                swatch(tr("Testo"), "sub-color", alpha: false)
                swatch(tr("Bordo"), "sub-border-color", alpha: false)
                swatch(tr("Sfondo"), "sub-back-color", alpha: true)
            }.padding(.vertical, 2)
            PropSlider(engine: engine, prop: "sub-border-size", label: tr("Bordo"), range: 0...10, step: 0.25)
            PropSlider(engine: engine, prop: "sub-shadow-offset", label: tr("Ombra"), range: 0...10, step: 0.25)
            PropSlider(engine: engine, prop: "sub-pos", label: tr("Posizione"), range: 0...100, step: 1, fmtv: { "\(Int($0))" })
            PropSlider(engine: engine, prop: "sub-scale", label: tr("Scala"), range: 0.3...3, step: 0.05, reset: 1)
            Toggle(tr("Usa il mio stile anche sui sottotitoli già stilizzati (ASS)"), isOn: Binding(get: { s.s("sub-ass-override") != "scale" && s.s("sub-ass-override") != "no" }, set: { engine.send(["a": "set", "p": "sub-ass-override", "v": $0 ? "force" : "scale"]) })).toggleStyle(.switch).font(.callout)
        }
    }
}

struct ImageTab: View {
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    var body: some View {
        Card(title: tr("Immagine"), symbol: "camera.filters") {
            ForEach([("brightness", tr("Luminosità"), -100.0...100.0, 1.0), ("contrast", tr("Contrasto"), -100.0...100.0, 1.0), ("saturation", tr("Saturazione"), -100.0...100.0, 1.0), ("gamma", "Gamma", -100.0...100.0, 1.0), ("hue", tr("Tonalità"), -100.0...100.0, 1.0)], id: \.0) { p in
                PropSlider(engine: engine, prop: p.0, label: p.1, range: p.2, step: p.3, reset: 0, fmtv: { String(Int($0)) }) }
        }
        Card(title: tr("Inquadratura"), symbol: "crop") {
            HStack { FieldLabel(tr("Proporzioni"))
                Picker("", selection: Binding(get: { aspectTag }, set: { engine.send(["a": "set", "p": "video-aspect-override", "v": $0]) })) {
                    ForEach([("-1", tr("Originali")), ("16:9", "16:9"), ("4:3", "4:3"), ("1.85:1", "1.85:1"), ("2.35:1", "2.35:1"), ("2.39:1", "2.39:1"), ("1:1", "1:1")], id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden() }
            ForEach([("video-zoom", tr("Zoom"), -1.0...2.0, 0.01), ("video-pan-x", tr("Sposta ←→"), -1.0...1.0, 0.01), ("video-pan-y", tr("Sposta ↑↓"), -1.0...1.0, 0.01), ("panscan", tr("Riempi (taglia)"), 0.0...1.0, 0.05)], id: \.0) { p in
                PropSlider(engine: engine, prop: p.0, label: p.1, range: p.2, step: p.3, reset: 0) }
            HStack { Toggle(tr("Deinterlaccia"), isOn: Binding(get: { s.b("deinterlace") }, set: { engine.send(["a": "set", "p": "deinterlace", "v": $0]) })).toggleStyle(.switch); Spacer()
                Button(tr("Ripristina")) { engine.send(["a": "resetvideo"]) }.buttonStyle(.bordered).controlSize(.small) }
        }
    }
    var aspectTag: String {
        let v = s.p("video-aspect-override"); guard let x = v.d ?? Double(v.s ?? "") else { return "-1" }
        for (t, r) in [("16:9", 16.0 / 9), ("4:3", 4.0 / 3), ("1.85:1", 1.85), ("2.35:1", 2.35), ("2.39:1", 2.39), ("1:1", 1.0)] where abs(r - x) < 0.01 { return t }
        return "-1"
    }
}

struct MoreTab: View {
    @AppStorage("timelineLock") private var locked = false
    @ObservedObject var engine: Engine
    var s: Snap { engine.snap }
    @State private var msg = ""
    var body: some View {
        Card(title: tr("Capitoli e fotogramma"), symbol: "list.number") {
            HStack { FieldLabel(tr("Capitolo"))
                Picker("", selection: Binding(get: { s.chapter ?? 0 }, set: { engine.send(["a": "chapter", "v": $0]) })) {
                    ForEach(Array(s.chapters.enumerated()), id: \.offset) { i, c in Text("\(c.t) (\(fmt(c.s)))").tag(i) } }.labelsHidden().disabled(s.chapters.isEmpty) }
            HStack(spacing: 8) {
                Button { engine.send(["a": "abloop"]) } label: { Label(s.ab[0] != nil ? tr("Loop A-B attivo") : tr("Loop A-B"), systemImage: "arrow.left.and.right") }.buttonStyle(.bordered).controlSize(.small)
                Button { engine.send(["a": "frameback"]) } label: { Image(systemName: "backward.frame") }.help(tr("Un fotogramma indietro"))
                Button { engine.send(["a": "frame"]) } label: { Image(systemName: "forward.frame") }.help(tr("Un fotogramma avanti"))
            }
        }.disabled(locked)
        RemoteCard()
        Card(title: tr("Messaggio sullo schermo della sala"), symbol: "text.bubble") {
            HStack { TextField(tr("Es. Si prega di spegnere i cellulari"), text: $msg).textFieldStyle(.roundedBorder); Button(tr("Mostra 8″")) { engine.send(["a": "text", "v": msg, "ms": 8000]) } }
        }
        Card(title: tr("Anteprima e informazioni"), symbol: "info.circle") {
            Toggle(tr("Anteprima del proiettore attiva"), isOn: Binding(get: { UserDefaults.standard.object(forKey: "preview") as? Bool ?? true }, set: { UserDefaults.standard.set($0, forKey: "preview") })).toggleStyle(.switch)
            Text(s.playing ? trf("%@ · %@\n%@\naudio %@\nfotogrammi persi: %d", s.info.res ?? "", s.info.fps.map { String(format: "%.3f fps", $0) } ?? "", s.info.vcodec ?? "", s.info.acodec ?? "", s.info.dropped ?? 0) : "—")
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        }
    }
}
