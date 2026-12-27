import Foundation
import Combine
import AppKit

func nowT() -> Double { Date().timeIntervalSince1970 }

/// La regia: sequenza della scena (film, neri, intervalli), controllo di mpv, riavvio se si pianta, salvataggio.
/// Tutto lo stato vive sulla coda `q`; l'interfaccia riceve un'istantanea aggiornata ogni secondo.
final class Engine: ObservableObject {
    @Published var snap = Snap()
    @Published var selection = Set<Int>()   // elementi selezionati nella scaletta (solo interfaccia)
    var selAnchor: Int?
    @Published var previewImage: NSImage?   // aggiornata dal motore, una volta al secondo, finché si proietta
    let q = DispatchQueue(label: "dolly.engine")
    let folder: String, home: String
    static var homePath: String { ProcessInfo.processInfo.environment["DOLLY_HOME"] ?? NSHomeDirectory() + "/Library/Application Support/Dolly" }
    private let mpv: Mpv
    var outputScreen: Int { mpv.screen }
    var playerBinary: String { mpv.binary }
    private var timer: DispatchSourceTimer?
    private var caff: Process?
    private var tickCount = 0

    private var items: [Item] = [], name = tr("Scena"), defpre = 0.0, defpost = 0.0, auto = true, loop = false, defsub = "file"   // defsub: sottotitoli di tutta la scena
    private var prefs: [String: Any] = [:], resume: [String: Any]?
    private var presets: [[String: Any]] = []   // preset degli intervalli (sfondo, testo, durata), validi per tutte le scalette
    private var splitting = false, splitDone = -1   // intervallo a metà film in corso / già fatto per questo film
    private var mode = "idle", idx = -1, sel = 0, next = -1, until = 0.0, label = ""
    private var pos = 0.0, dur = 0.0, loadedAt = 0.0, shown = 0, retries = 0, fails = 0, restarts = 0, lastSave = 0.0
    private var err: String?, quitting = false, pvData: Data?, pvT = 0.0
    private var previewOn = UserDefaults.standard.object(forKey: "preview") as? Bool ?? true
    private var langPending = false, langTries = 0   // scelta di audio/sottotitoli del film appena partito
    private var loopFile = false   // "ripeti questo film": vale solo per il film in corso, al successivo si azzera
    private var fileSets: [String: [String: Any]] = [:]   // impostazioni ricordate per file (percorso -> tracce e sincronie): valgono in ogni scaletta e dopo un riavvio
    static let fileProps: Set<String> = ["audio-delay", "sub-delay"]   // proprietà che appartengono al singolo file, non a tutta la sala

    init(folder: String, mpvBinary: String, extra: [String], windowed: Bool, screen: Int, autoresume: Bool, resetPlaylist: Bool = false) throws {
        self.folder = (folder as NSString).expandingTildeInPath
        home = Engine.homePath
        try FileManager.default.createDirectory(atPath: home + "/playlists", withIntermediateDirectories: true)
        mpv = Mpv(binary: mpvBinary, extra: extra, windowed: windowed, screen: screen)
        loadCurrent(); loadFileSets(); killOrphans(); presets = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: home + "/presets.json")))) as? [[String: Any]] ?? []
        if resetPlaylist { items = videosIn(self.folder).map { Item(path: $0) }; idx = -1; sel = 0; resume = nil }   // cartella cambiata: la scaletta riparte dai suoi film
        try mpv.start(); applyPrefs()
        if autoresume, let r = resume, let i = asInt(r["idx"]), i < items.count, nowT() - (asDouble(r["t"]) ?? 0) < 60 {   // riavvio dopo un arresto imprevisto, a proiezione in corso
            log("riprendo da solo:", r); load(i, start: asDouble(r["pos"]) ?? 0)
        }
        let c = Process(); c.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate"); c.arguments = ["-dis", "-w", String(getpid())]   // il Mac non deve dormire durante la proiezione
        if (try? c.run()) != nil { caff = c }
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.tickLoop() }; t.resume(); timer = t
    }

    // MARK: persistenza
    private var cfile: String { home + "/current.json" }
    private func dump() -> [String: Any] {
        ["name": name, "items": items.map { $0.dict }, "defpre": defpre, "defpost": defpost, "auto": auto, "loop": loop, "defsub": defsub, "prefs": prefs, "resume": resume as Any? ?? NSNull()]
    }
    private func writeJSON(_ obj: Any, to path: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let tmp = path + ".tmp"
        if (try? d.write(to: URL(fileURLWithPath: tmp))) != nil { _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmp)) }
    }
    private func writePresets() { writeJSON(presets, to: home + "/presets.json") }
    private func save() { writeJSON(dump(), to: cfile) }
    private func loadCurrent() {
        let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: cfile)))) as? [String: Any] ?? [:]
        name = asString(d["name"]) ?? tr("Scena"); defpre = asDouble(d["defpre"]) ?? 0; defpost = asDouble(d["defpost"]) ?? 0
        auto = asBool(d["auto"]) ?? true; loop = asBool(d["loop"]) ?? false; prefs = (d["prefs"] as? [String: Any] ?? [:]).filter { $0.key != "loop-file" && $0.key != "speed" && !Engine.fileProps.contains($0.key) }
        defsub = ["file", "none", "forced", "full"].contains(asString(d["defsub"]) ?? "") ? asString(d["defsub"])! : "file"
        resume = d["resume"] as? [String: Any]
        items = (d["items"] as? [[String: Any]] ?? []).map { Item(dict: $0) }
        if items.isEmpty { items = videosIn(folder).map { Item(path: $0) } }
    }
    // MARK: impostazioni ricordate per file
    private var fsFile: String { home + "/file-settings.json" }
    private func loadFileSets() { fileSets = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: fsFile)))) as? [String: [String: Any]] ?? [:] }
    private var curFilm: Item? { mode == "playing" && items.indices.contains(idx) && items[idx].kind == "film" ? items[idx] : nil }
    /// Ricorda (o dimentica, con nil) un'impostazione di un file e scrive subito su disco.
    private func remember(_ path: String, _ key: String, _ value: Any?) {
        var e = fileSets[path] ?? [:]
        if e[key] == nil && value == nil { return }
        e[key] = value
        fileSets[path] = e.isEmpty ? nil : e
        writeJSON(fileSets, to: fsFile)
    }
    private func forgetTrack(_ path: String, _ a: String) { remember(path, a, nil); remember(path, a + "-label", nil) }
    /// La traccia appena scelta a mano sul film in corso diventa quella del file.
    private func rememberTrack(_ a: String, _ v: String, _ film: Item) {
        if v == "auto" { forgetTrack(film.path, a); return }
        guard v == "no" || Int(v) != nil else { return }
        let tl = (try? mpv.get(["track-list"]))?["track-list"] as? [[String: Any]] ?? []
        let t = tl.first { ($0["type"] as? String) == (a == "aid" ? "audio" : "sub") && asInt($0["id"]) == Int(v) }
        remember(film.path, a, v == "no" ? "no" as Any : Int(v)! as Any)
        remember(film.path, a + "-label", t.map(trackLabel) ?? (v == "no" ? nil : "\(v)"))
    }
    private func trackLabel(_ x: [String: Any]) -> String {
        var parts: [String] = []
        for k in ["lang", "title", "codec"] { if let s = asString(x[k]), !s.isEmpty { parts.append(s) } }
        if let n = asInt(x["demux-channel-count"]), n > 0 { parts.append("\(n)ch") }
        return parts.isEmpty ? trf("traccia %d", asInt(x["id"]) ?? 0) : parts.joined(separator: " · ")
    }
    /// Riassunto per la scaletta di ciò che il file ricorda.
    private func fileMemo(_ path: String) -> String {
        guard let e = fileSets[path] else { return "" }
        var p: [String] = []
        if e["aid"] != nil { p.append("audio: " + (asString(e["aid-label"]) ?? "?")) }
        if let v = e["sid"] { p.append(tr("sott.") + ": " + (asString(v) == "no" ? tr("nessuno") : asString(e["sid-label"]) ?? "?")) }
        if let v = asDouble(e["audio-delay"]) { p.append(trf("sincronia %@ s", String(format: "%+.2f", v))) }
        if let v = asDouble(e["sub-delay"]) { p.append(trf("ritardo sott. %@ s", String(format: "%+.1f", v))) }
        return p.joined(separator: " · ")
    }
    private func resetFile(_ i: Int) {
        guard items.indices.contains(i), items[i].kind == "film" else { return }
        let path = items[i].path
        if fileSets.removeValue(forKey: path) != nil { writeJSON(fileSets, to: fsFile) }
        items[i].alang = ""; items[i].slang = ""; items[i].submode = nil; items[i].vol = nil
        guard let f = curFilm, f.path == path else { return }
        let sm = subMode(f)
        _ = try? mpv.ipc([["set_property", "alang", f.alang.isEmpty ? "ita,it,eng,en" : f.alang], ["set_property", "slang", f.slang], ["set_property", "aid", "auto"], ["set_property", "sid", sm == "none" ? "no" : "auto"],
                          ["set_property", "audio-delay", 0], ["set_property", "sub-delay", 0]])   // vale subito sul film in corso
        langPending = true; langTries = 0
    }

    private func plPath(_ n: String) -> String {
        let ok = n.filter { $0.isLetter || $0.isNumber || " -_()".contains($0) }.trimmingCharacters(in: .whitespaces)
        return home + "/playlists/" + ok + ".json"
    }
    private func savedLists() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home + "/playlists")) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    // MARK: mpv
    private func killOrphans() {
        // se una copia precedente è stata uccisa di forza, il suo mpv resterebbe aperto sullo schermo: lo chiudiamo
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "pid=,args="]
        let pipe = Pipe(); p.standardOutput = pipe; guard (try? p.run()) != nil else { return }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""; p.waitUntilExit()
        let re = try! NSRegularExpression(pattern: "--input-ipc-server=\\S*dolly-(\\d+)-\\d+\\.sock")
        for line in out.split(separator: "\n") {
            let l = String(line)
            guard let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), let r = Range(m.range(at: 1), in: l),
                  let owner = Int32(l[r]), owner != getpid(), let pid = Int32(l.split(separator: " ").first ?? "") else { continue }
            if Darwin.kill(owner, 0) != 0 && errno == ESRCH { log("chiudo un mpv rimasto aperto:", pid); Darwin.kill(pid, SIGKILL) }
        }
    }
    /// Stile iniziale dei sottotitoli. Lo stile di Dolly vale anche sui sottotitoli già stilizzati (ASS): altrimenti il cambio di font o colore non si vedrebbe su quei film.
    static let subStyleDefaults: [String: Any] = ["sub-font": "sans-serif", "sub-font-size": 38.0, "sub-color": "#FFFFFF", "sub-border-color": "#000000", "sub-border-size": 1.65,
        "sub-back-color": "#00000000", "sub-shadow-offset": 0.0, "sub-bold": false, "sub-italic": false, "sub-pos": 100.0, "sub-scale": 1.0, "sub-ass-override": "force"]
    private func applyPrefs() {
        var cmds: [[Any]] = [["set_property", "sub-ass-override", "force"]]
        cmds += prefs.map { ["set_property", $0.key, $0.value] }
        if !cmds.isEmpty { do { try mpv.ipc(cmds) } catch { log("prefs:", error) } }
    }
    private func respawn(_ why: String) {
        log("RIAVVIO mpv:", why); restarts += 1
        mpv.kill()
        do { try mpv.start() } catch { log("mpv non riparte:", error); return }
        fails = 0; applyPrefs()
        if mode == "playing" { load(idx, start: max(0, pos - 1)) }
        else if mode == "wait" { shown = 0; if items.indices.contains(idx) { if showingImage { try? showImage(items[idx]) } else { startBg(items[idx]) } } }
    }
    private func pre(_ i: Int) -> Double { items[i].pre ?? defpre }
    private func post(_ i: Int) -> Double { items[i].post ?? defpost }

    // MARK: sequenza
    private func load(_ i: Int, start: Double = 0) {
        guard items.indices.contains(i) else { return }
        restoreFade()
        let it = items[i]
        splitting = false; if start == 0 { splitDone = -1 }
        if it.kind == "pausa" || it.kind == "nero" {   // intervallo (testo e conto alla rovescia) o nero puro: schermo nero per un tempo
            startBg(it); mode = "wait"; idx = i; sel = i; until = nowT() + it.secs; shown = 0; err = nil; return
        }
        if !FileManager.default.fileExists(atPath: it.path) {
            err = trf("file mancante: %@", it.title); log(err!); advance(i); return
        }
        if it.kind == "immagine" {
            do { try showImage(it) } catch { err = "\(error)"; log(err!); advance(i); return }
            mode = "wait"; idx = i; sel = i; loadedAt = nowT(); until = loadedAt + (it.secs > 0 ? it.secs : 1e9); shown = 0; err = nil; resume = nil; return
        }
        // lingue e livello di questo film (le opzioni valgono per il file che sta per essere aperto)
        let sm = subMode(it)
        var cmds: [[Any]] = [["set_property", "alang", it.alang.isEmpty ? "ita,it,eng,en" : it.alang], ["set_property", "slang", it.slang], ["set_property", "sid", sm == "none" ? "no" : "auto"],
                             ["set_property", "aid", "auto"], ["set_property", "vid", "auto"]]   // le scelte fatte su un film (traccia audio, "nero immagine") non devono passare al successivo
        if let v = it.vol { cmds.append(["set_property", "volume", v]); prefs["volume"] = v }
        let fs = fileSets[it.path] ?? [:]   // ciò che questo file ricorda: le tracce entrano con il caricamento, così non si sente né si vede quella sbagliata nemmeno per un attimo
        for p in Engine.fileProps.sorted() { cmds.append(["set_property", p, asDouble(fs[p]) ?? 0]) }
        if asInt(fs["sid"]) != nil { cmds.append(["set_property", "sub-visibility", true]) }
        langPending = it.kind == "film" && (!it.alang.isEmpty || !it.slang.isEmpty || sm == "forced" || sm == "full" || fs["aid"] != nil || fs["sid"] != nil); langTries = 0
        if start == 0 { loopFile = it.loop != 0 }   // un nuovo film parte con la sua ripetizione (nessuna, infinita o N volte); una ripresa dopo un blocco mantiene lo stato attuale
        cmds.append(["set_property", "loop-file", start == 0 ? (it.loop < 0 ? "inf" : it.loop > 0 ? String(it.loop) : "no") : (loopFile ? "inf" : "no")])
        var target = it.path, opts: [String] = []
        for a in ["aid", "sid"] { if let v = fs[a].flatMap({ asString($0) }) { opts.append("\(a)=\(v)") } }
        if Dcp.isCPLPath(it.path) {   // DCP: lista di montaggio con video e audio di tutti i reel, più i sottotitoli di testo
            do {
                let d = try Dcp.prepare(cpl: it.path, cacheDir: home + "/dcp-cache"); target = d.edl
                if let s = d.subs { opts.append("sub-files=%\(s.utf8.count)%\(s)") }
            } catch { err = "\(error)"; log(err!); advance(i); return }
        }
        if start > 0 { opts.append("start=\(start)") }
        let ld: [Any] = opts.isEmpty ? ["loadfile", target, "replace"] : ["loadfile", target, "replace", -1, opts.joined(separator: ",")]
        do { try mpv.ipc(cmds + [ld, ["set_property", "pause", false]]) } catch { log("loadfile:", error); return }
        mode = "playing"; idx = i; sel = i; loadedAt = nowT(); pos = start; dur = 0; err = nil
        if start == 0 { retries = 0 }
    }
    /// Schermo dell'intervallo: lo sfondo scelto in loop (opzioni valide solo per quel file), altrimenti nero.
    private func startBg(_ it: Item) {
        restoreFade()
        guard !it.bg.isEmpty, FileManager.default.fileExists(atPath: it.bg) else { _ = try? mpv.ipc([["stop"]]); return }
        let file = isImagePath(it.bg) ? (try? Images.prepare(it.bg, cacheDir: home + "/img-cache")) ?? it.bg : it.bg
        let opts = "loop-file=inf,image-display-duration=inf,mute=\(it.bgaudio ? "no" : "yes"),pause=no,aid=\(it.bgaudio ? "auto" : "no"),sid=no"
        do { try mpv.ipc([["set_property", "loop-file", "no"], ["loadfile", file, "replace", -1, opts], ["set_property", "pause", false]]) } catch { log("sfondo:", error); _ = try? mpv.ipc([["stop"]]) }
    }
    /// Immagine della scaletta sullo schermo della sala: resta ferma finché la regia non passa oltre.
    private func showImage(_ it: Item) throws {
        let file = try Images.prepare(it.path, cacheDir: home + "/img-cache")
        let loop = file.lowercased().hasSuffix(".gif") ? "inf" : "no"   // le GIF animate ricominciano
        try mpv.ipc([["set_property", "loop-file", "no"], ["loadfile", file, "replace", -1, "loop-file=\(loop),image-display-duration=inf,aid=no,sid=no,vid=auto,pause=no"], ["set_property", "pause", false]])
    }
    /// L'elemento in attesa sullo schermo è un'immagine della scaletta.
    private var showingImage: Bool { mode == "wait" && !splitting && items.indices.contains(idx) && items[idx].kind == "immagine" }
    /// Fine dell'intervallo a metà film: il film riparte dal punto in cui si era fermato.
    private func endSplit() { _ = try? mpv.ipc([["show-text", "", 1]]); load(idx, start: items[idx].split) }
    private func gap(_ i: Int, _ secs: Double, _ lab: String) {
        if mode == "playing" || mode == "wait" { _ = try? mpv.ipc([["stop"]]) }
        mode = "gap"; next = i; sel = i; until = nowT() + secs; label = lab
        if secs <= 0 { load(i) }
    }
    private func stopAll() { _ = try? mpv.ipc([["stop"]]); restoreFade(); mode = "idle"; resume = nil; save() }
    /// L'elemento i è finito (o saltato): passa al successivo con il nero tra i due.
    private func advance(_ i: Int) {
        restoreFade()
        if showingImage { _ = try? mpv.ipc([["stop"]]) }   // l'immagine non deve restare sullo schermo se la sequenza si ferma qui
        var n = i + 1
        if n >= items.count {
            if !(loop && auto && !items.isEmpty) { mode = "idle"; resume = nil; sel = max(0, min(i, items.count - 1)); save(); return }
            n = 0
        }
        sel = n
        if !auto { mode = "idle"; resume = nil; save(); return }
        let secs = post(i) + pre(n)
        gap(n, secs, secs > 0 ? tr("Nero tra i film") : "")
    }
    private func tickLoop() {
        do { try tick() } catch { log("errore tick:", error) }
        tickCount += 1; if tickCount % 4 == 0 { publish(); refreshPreview() }
    }
    private func tick() throws {
        if quitting { return }
        if !mpv.alive { respawn(tr("processo terminato")); return }
        let now = nowT()
        if mode == "gap" && now >= until { load(next) }
        else if mode == "wait" {
            let left = until - now
            if showingImage && now - loadedAt > 2 && now - loadedAt < 3, asBool((try? mpv.get(["idle-active"]))?["idle-active"]) == true { err = trf("%@: non riproducibile, passo oltre", items[idx].title); advance(idx); return }
            if left <= 0 { if splitting { endSplit(); return }; if items[idx].kind == "pausa" { _ = try? mpv.ipc([["show-text", "", 1]]) }; advance(idx); return }
            if Int(left) != shown && (items[idx].kind == "pausa" || splitting) {   // una volta al secondo: testo + tempo che manca, sullo schermo della sala
                shown = Int(left); let txt = items[idx].kind == "pausa" || !items[idx].text.isEmpty ? items[idx].text : tr("Intervallo")
                _ = try? mpv.ipc([["show-text", (txt.isEmpty ? "" : txt + "\n") + String(format: "%d:%02d", Int(left) / 60, Int(left) % 60), 1500]])
            }
        } else if mode == "playing" {
            let r: [String: Any]
            do { r = try mpv.get(["idle-active", "time-pos", "duration"]); fails = 0 }
            catch { fails += 1; log(tr("mpv non risponde"), fails, error); if fails >= 3 { respawn(tr("non risponde")) }; return }
            if asBool(r["idle-active"]) == true {
                if now - loadedAt < 2 { return }   // caricamento in corso
                if dur > 0 && pos < dur - 5 && retries < 2 {   // fine anomala: riprova dal punto in cui era
                    retries += 1; let msg = trf("interrotto a %ds, riprendo", Int(pos)); log(msg); load(idx, start: max(0, pos - 1)); err = msg
                } else {
                    if dur == 0 { err = trf("%@: non riproducibile, passo oltre", items[idx].title) }
                    advance(idx)
                }
            } else {
                if let t = asDouble(r["time-pos"]), t != 0 { pos = t }
                let sp = items[idx].split   // punto di divisione: il film si ferma e parte l'intervallo (secs/text del film)
                if sp > 0 && items[idx].kind == "film" && splitDone != idx && pos >= sp && pos < sp + 3 && !(asBool(r["pause"]) ?? false) {
                    splitDone = idx; startBg(items[idx]); mode = "wait"; splitting = true; until = now + items[idx].secs; shown = 0; return
                }
                if let d = asDouble(r["duration"]), d != 0 { dur = d }
                if langPending { applyLangs(items[idx]) }
                if now - lastSave > 2 { lastSave = now; resume = ["idx": idx, "pos": pos, "t": now]; save() }
            }
        }
    }

    // MARK: lingue
    private func langMatch(_ track: String, _ want: String) -> Bool {
        let t = track.lowercased(), w = want.lowercased().trimmingCharacters(in: .whitespaces)
        if t.isEmpty || w.isEmpty { return false }
        if t == w || t.hasPrefix(w) || w.hasPrefix(t) { return true }
        let alias: [String: Set<String>] = ["fre": ["fra", "fr"], "fra": ["fre", "fr"], "ger": ["deu", "de"], "deu": ["ger", "de"], "dut": ["nld", "nl"], "chi": ["zho", "zh"], "gre": ["ell", "el"]]
        return alias[t]?.contains(w) == true || alias[w]?.contains(t) == true
    }
    /// Modo sottotitoli effettivo di un film: il suo, altrimenti quello della scena (una lingua scritta sul film vale come "completi" se la scena dice "come nel file" o "nessuno").
    private func subMode(_ it: Item) -> String {
        if let m = it.submode { return m }
        if !it.slang.isEmpty && (defsub == "file" || defsub == "none") { return "full" }
        return defsub
    }
    private func isForced(_ t: [String: Any]) -> Bool {
        (asBool(t["forced"]) ?? false) || (asString(t["title"]) ?? "").range(of: "forz|forced|signs|songs|cartell", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Sceglie audio e sottotitoli del film in corso secondo lingue e modo (come nel file / nessuno / solo forzati / completi).
    /// Tra tracce nella stessa lingua distingue le "forzate" (poche battute, solo dialoghi stranieri) da quelle complete.
    private func applyLangs(_ it: Item) {
        langTries += 1; if langTries > 20 { langPending = false; return }
        guard let r = try? mpv.get(["track-list"]), let tl = r["track-list"] as? [[String: Any]], tl.contains(where: { $0["type"] as? String == "audio" }) else { return }
        langPending = false
        var cmds: [[Any]] = []
        let audios = tl.filter { $0["type"] as? String == "audio" }
        var audioLang = asString(audios.first { asBool($0["selected"]) ?? false }?["lang"]) ?? ""
        let subs = tl.filter { $0["type"] as? String == "sub" }
        // una traccia scelta a mano vale più delle lingue; se nel file non esiste più (file sostituito) si dimentica e decide la regola normale
        var keepA = false, keepS = false, stale = false
        if let id = asInt(fileSets[it.path]?["aid"]) {
            if audios.contains(where: { asInt($0["id"]) == id }) { keepA = true } else { forgetTrack(it.path, "aid"); stale = true }
        }
        if let v = fileSets[it.path]?["sid"] {
            if asString(v) == "no" || subs.contains(where: { asInt($0["id"]) == asInt(v) }) { keepS = true } else { forgetTrack(it.path, "sid"); stale = true }
        }
        if stale { load(idx, start: pos > 1 ? pos : 0); return }   // mpv è partito senza quella traccia e "auto" a film aperto non la riassegna: si ricarica, ora senza la scelta non valida
        let wantA = keepA ? [] : it.alang.split(separator: ",").map(String.init)
        outer: for w in wantA { for tr in audios { if langMatch(asString(tr["lang"]) ?? "", w), let id = asInt(tr["id"]) { cmds.append(["set_property", "aid", id]); audioLang = asString(tr["lang"]) ?? audioLang; break outer } } }
        let mode = keepS ? "keep" : subMode(it)
        var wantS = it.slang.split(separator: ",").map(String.init)
        if wantS.isEmpty && (mode == "forced" || mode == "full") && !audioLang.isEmpty { wantS = [audioLang] }
        func pick(_ pool: [[String: Any]]) -> Int? {
            for w in wantS { if let tr = pool.first(where: { langMatch(asString($0["lang"]) ?? "", w) }), let id = asInt(tr["id"]) { return id } }
            return nil
        }
        switch mode {
        case "keep": break
        case "none": cmds.append(["set_property", "sid", "no"])
        case "forced":
            if let id = pick(subs.filter { isForced($0) }) ?? subs.first(where: { isForced($0) }).flatMap({ asInt($0["id"]) }) { cmds.append(["set_property", "sid", id]); cmds.append(["set_property", "sub-visibility", true]) }
            else { cmds.append(["set_property", "sid", "no"]) }
        case "full":
            let full = subs.filter { !isForced($0) }
            if let id = pick(full) ?? full.first.flatMap({ asInt($0["id"]) }) { cmds.append(["set_property", "sid", id]); cmds.append(["set_property", "sub-visibility", true]) }
            else { cmds.append(["set_property", "sid", "no"]) }
        default:   // "file": decide il file (traccia predefinita); se è scritta una lingua si prende la traccia completa in quella lingua
            if !it.slang.isEmpty, let id = pick(subs.filter { !isForced($0) }) ?? pick(subs) { cmds.append(["set_property", "sid", id]); cmds.append(["set_property", "sub-visibility", true]) }
            else { cmds.append(["set_property", "sid", "auto"]) }
        }
        if !cmds.isEmpty { _ = try? mpv.ipc(cmds) }
    }

    // MARK: comandi
    private func base() -> Int { (mode == "playing" || mode == "wait") ? idx : sel }
    private func startItem(_ i: Int) { if items.indices.contains(i) { gap(i, pre(i), pre(i) > 0 ? tr("Nero prima del film") : "") } }
    private func num(_ d: [String: Any], _ k: String) throws -> Double {
        guard let v = asDouble(d[k]) else { throw DollyError(trf("valore non valido per %@", k)) }
        return v
    }
    private func optNum(_ v: Any?) throws -> Double? {
        if v == nil || v is NSNull || (v as? String) == "" { return nil }
        guard let x = asDouble(v) else { throw DollyError(tr("valore non valido")) }
        return max(0, x)
    }
    private func setProp(_ p: String, _ v: Any?) throws {
        guard let k = PROPS[p] else { throw DollyError(trf("proprietà non ammessa: %@", p)) }
        let val: Any
        switch k.kind {
        case "b": val = asBool(v) ?? false
        case "f": guard let x = asDouble(v) else { throw DollyError(tr("numero non valido")) }; val = max(k.lo, min(k.hi, x))
        default: val = String((asString(v) ?? "").prefix(100))
        }
        if p.hasSuffix("color"), (val as! String).range(of: "^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$", options: .regularExpression) == nil { throw DollyError(trf("colore non valido: %@", "\(val)")) }
        if p == "sub-ass-override", !["no", "yes", "scale", "force", "strip"].contains(val as! String) { throw DollyError(trf("valore non valido: %@", "\(val)")) }
        if p == "loop-file" { loopFile = (val as? String) != "no"; try mpv.ipc([["set_property", p, val]]); return }
        if Engine.fileProps.contains(p) {   // sincronie: appartengono al film in corso, non passano al successivo
            try mpv.ipc([["set_property", p, val]])
            if let f = curFilm { remember(f.path, p, abs(val as! Double) < 0.0005 ? nil : val) }
            return
        }
        if fadeBase != nil && (p == "volume" || p == "brightness") {
            if p == "volume" { fadeBase?.volume = val as! Double } else { fadeBase?.brightness = val as! Double }
            prefs[p] = val; return
        }
        prefs[p] = val; try mpv.ipc([["set_property", p, val]])
    }
    private func removeItem(_ i: Int) {
        guard items.indices.contains(i) else { return }
        items.remove(at: i)
        if idx == i && (mode == "playing" || mode == "wait") { stopAll() } else if idx > i { idx -= 1 }
        if mode == "gap" && next == i { stopAll() } else if next > i { next -= 1 }
        sel = min(sel <= i ? sel : sel - 1, max(0, items.count - 1))
    }
    private func moveItem(_ i: Int, _ dlt: Int) {
        let j = i + dlt
        guard items.indices.contains(i), items.indices.contains(j) else { return }
        items.swapAt(i, j)
        func fix(_ v: Int) -> Int { v == i ? j : v == j ? i : v }
        idx = fix(idx); next = fix(next); sel = fix(sel)
    }
    private func reorderItem(_ f: Int, _ t: Int) {   // trascinamento: l'elemento f va in posizione t
        guard items.indices.contains(f), items.indices.contains(t), f != t else { return }
        let it = items.remove(at: f); items.insert(it, at: t)
        func fix(_ k: Int) -> Int { k == f ? t : (f < t && k > f && k <= t) ? k - 1 : (f > t && k >= t && k < f) ? k + 1 : k }
        idx = fix(idx); next = fix(next); sel = fix(sel)
    }
    /// Toglie più elementi insieme (indici qualunque, anche ripetuti o fuori range). Si va dal fondo, così gli indici restano validi.
    private func removeItems(_ list: [Int]) {
        for i in Set(list).filter({ items.indices.contains($0) }).sorted(by: >) { removeItem(i) }
    }
    /// Sposta più elementi insieme (mantengono l'ordine reciproco): il blocco va dopo (after) o prima dell'elemento t, che non deve far parte del blocco.
    private func reorderItems(_ from: [Int], _ t: Int, after: Bool) {
        guard let order = blockOrder(count: items.count, chosen: Set(from), to: t, after: after) else { return }
        var inv: [Int: Int] = [:]; for (n, o) in order.enumerated() { inv[o] = n }
        items = order.map { items[$0] }
        func fix(_ k: Int) -> Int { k >= 0 ? (inv[k] ?? k) : k }
        idx = fix(idx); next = fix(next); sel = fix(sel); splitDone = fix(splitDone)
    }
    private func importM3U(_ path: String) {
        let baseDir = (path as NSString).deletingLastPathComponent
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let paths = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { $0.hasPrefix("/") ? $0 : baseDir + "/" + $0 }
        if mode != "idle" { stopAll() }
        name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension; idx = -1; sel = 0
        items = paths.flatMap { videosIn($0, images: true) }.map { Item.file($0) }
    }
    private func loadList(_ n: String) throws {
        guard let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: plPath(n))))) as? [String: Any] else { throw DollyError(tr("scaletta non trovata")) }
        if mode != "idle" { stopAll() }
        name = asString(d["name"]) ?? n; items = (d["items"] as? [[String: Any]] ?? []).map { Item(dict: $0) }
        defpre = asDouble(d["defpre"]) ?? 0; defpost = asDouble(d["defpost"]) ?? 0; auto = asBool(d["auto"]) ?? true; loop = asBool(d["loop"]) ?? false
        defsub = ["file", "none", "forced", "full"].contains(asString(d["defsub"]) ?? "") ? asString(d["defsub"])! : "file"; idx = -1; sel = 0
    }

    // time-pos può già indicare la destinazione mentre mpv sta ancora decodificando il seek.
    private func stepFrame(back: Bool) throws {
        guard mode == "playing" else { return }
        let deadline = nowT() + 0.45
        while nowT() < deadline {
            let state = try mpv.get(["seeking"])
            if asBool(state["seeking"]) != true { break }
            Thread.sleep(forTimeInterval:0.01)
        }
        try mpv.ipc([[back ? "frame-back-step" : "frame-step"]])
    }

    private var fadeBase: (volume:Double, brightness:Double)?
    private var fadeID = 0
    private func restoreFade() {
        guard let base = fadeBase else { return }
        fadeID += 1; fadeBase = nil
        _ = try? mpv.ipc([["set_property","brightness",base.brightness],["set_property","volume",base.volume]])
    }
    private func fade() throws {
        guard mode == "playing" else { return }
        let current = try mpv.get(["volume","brightness"])
        guard let volume = asDouble(current["volume"]), let brightness = asDouble(current["brightness"]) else { return }
        let returning = fadeBase != nil
        if !returning { fadeBase = (volume,brightness) }
        guard let base = fadeBase else { return }
        fadeID += 1
        let token = fadeID
        for step in 1...30 {
            q.asyncAfter(deadline:.now()+Double(step)/20) { [self] in
                guard token == fadeID else { return }
                let f = Double(step)/30
                let v = volume + ((returning ? base.volume : 0)-volume)*f
                let b = brightness + ((returning ? base.brightness : -100)-brightness)*f
                _ = try? mpv.ipc([["set_property","volume",v],["set_property","brightness",b]])
                if step == 30 { if returning { fadeBase = nil }; publish() }
            }
        }
    }

    func act(_ d: [String: Any]) throws {
        guard let a = d["a"] as? String else { throw DollyError(tr("comando mancante")) }
        switch a {
        case "play": startItem(Int(try num(d, "i")))
        case "toggle":   // play/pausa: se non sta suonando niente parte l'elemento selezionato
            if mode == "playing" { try mpv.ipc([["cycle", "pause"]]) } else if mode == "idle" { startItem(sel) }
        case "skipgap":
            if mode == "gap" { load(next) } else if mode == "wait" { if splitting { endSplit() } else { _ = try? mpv.ipc([["show-text", "", 1]]); advance(idx) } }
        case "extend": if mode == "wait" { until += asDouble(d["v"]) ?? 60 }   // intervallo più lungo
        case "next": startItem(base() + 1)
        case "prev":   // va sempre all'elemento precedente; solo sul primo (non c'è un precedente) riporta il film all'inizio
            if base() == 0 { if mode == "playing" { try mpv.ipc([["seek", 0, "absolute"]]) } else { startItem(0) } } else { startItem(base() - 1) }
        case "stop": stopAll()
        case "resume":
            if let r = resume, let i = asInt(r["idx"]), i < items.count { load(i, start: asDouble(r["pos"]) ?? 0) }
        case "seek": try mpv.ipc([["seek", try num(d, "v"), asString(d["m"]) ?? "absolute"]])
        case "fade": try fade()
        case "fineSeek": try mpv.ipc([["set_property","pause",true],["seek",try num(d,"v"),"absolute+exact"]])
        case "frame": try stepFrame(back:false)
        case "frameback": try stepFrame(back:true)
        case "abloop": try mpv.ipc([["ab-loop"]])
        case "chapter": try mpv.ipc([["set_property", "chapter", Int(try num(d, "v"))]])
        case "aid", "sid", "vid":
            let v = asString(d["v"]) ?? "no"
            try mpv.ipc([["set_property", a, (v == "no" || v == "auto") ? v : (Int(v) ?? 0)]])
            if a != "vid", let f = curFilm { rememberTrack(a, v, f) }   // da qui in poi il file riparte sempre con questa traccia
        case "set": try setProp(d["p"] as? String ?? "", d["v"])
        case "resetsubstyle":   // torna allo stile iniziale e dimentica quello salvato
            for (p, v) in Engine.subStyleDefaults { prefs.removeValue(forKey: p); try mpv.ipc([["set_property", p, v]]) }
        case "setmany": for (p, v) in (d["props"] as? [String: Any] ?? [:]) { try setProp(p, v) }
        case "text": try mpv.ipc([["show-text", String((asString(d["v"]) ?? "").prefix(200)), asInt(d["ms"]) ?? 5000]])
        case "resetvideo":
            for p in ["brightness", "contrast", "saturation", "gamma", "hue", "video-zoom", "video-pan-x", "video-pan-y", "panscan"] { try setProp(p, 0) }
            try setProp("video-aspect-override", "-1")
        case "defaults":
            if let v = asDouble(d["defpre"]) { defpre = max(0, v) }
            if let v = asDouble(d["defpost"]) { defpost = max(0, v) }
            if let v = asBool(d["auto"]) { auto = v }
            if let v = asBool(d["loop"]) { loop = v }
            if let v = asString(d["defsub"]), ["file", "none", "forced", "full"].contains(v) { defsub = v; if mode == "playing" { langPending = true; langTries = 0 } }   // vale subito sul film in corso
        case "add":   // "at": posizione di inserimento (trascinamento dal Finder tra due righe); senza, in fondo
            let new = (d["paths"] as? [String] ?? []).flatMap { videosIn(($0 as NSString).expandingTildeInPath, images: true) }.map { Item.file($0) }
            if let at = asInt(d["at"]), (0...items.count).contains(at), !new.isEmpty {
                items.insert(contentsOf: new, at: at)
                func shift(_ k: Int) -> Int { k >= at ? k + new.count : k }   // chi sta dopo il punto di inserimento scala in avanti
                if idx >= 0 { idx = shift(idx) }; if next >= 0 { next = shift(next) }; sel = shift(sel)
            } else { items += new }
        case "addblack": items.append(Item(path: "", kind: "nero", secs: max(0.5, asDouble(d["secs"]) ?? 5)))
        case "addpause": items.append(Item(path: "", kind: "pausa", secs: max(1, asDouble(d["secs"]) ?? 600), text: String((asString(d["text"]) ?? tr("Intervallo")).prefix(100))))
        case "addlib":
            let fs = videosIn(folder)
            if let i = asInt(d["i"]) { guard fs.indices.contains(i) else { throw DollyError(tr("indice fuori range")) }; items.append(Item(path: fs[i])) }
            else { items += fs.map { Item(path: $0) } }
        case "remove": removeItem(asInt(d["i"]) ?? -1)
        case "move": moveItem(asInt(d["i"]) ?? -1, asInt(d["d"]) ?? 0)
        case "reorder": reorderItem(asInt(d["from"]) ?? -1, asInt(d["to"]) ?? -1)
        case "removemany": removeItems((d["indices"] as? [Any] ?? []).compactMap { asInt($0) })
        case "reordermany": reorderItems((d["from"] as? [Any] ?? []).compactMap { asInt($0) }, asInt(d["to"]) ?? -1, after: asBool(d["after"]) ?? false)
        case "clear": if mode != "idle" { stopAll() }; items = []; sel = 0; idx = -1
        case "setitem":
            guard let i = asInt(d["i"]), items.indices.contains(i) else { throw DollyError(tr("indice fuori range")) }
            let before = items[i]
            defer {   // cambiare lingua o modo è una scelta più recente della traccia ricordata: altrimenti non avrebbe effetto
                if items.indices.contains(i), items[i].kind == "film" {
                    if items[i].alang != before.alang { forgetTrack(items[i].path, "aid") }
                    if items[i].slang != before.slang || items[i].submode != before.submode { forgetTrack(items[i].path, "sid") }
                }
            }
            if d.keys.contains("pre") { items[i].pre = try optNum(d["pre"]) }
            if d.keys.contains("post") { items[i].post = try optNum(d["post"]) }
            if d.keys.contains("vol") { items[i].vol = try optNum(d["vol"]) }
            if let v = asDouble(d["secs"]) { items[i].secs = max(items[i].kind == "nero" ? 0.5 : items[i].kind == "immagine" ? 0 : 1, v) }
            if let v = asString(d["bg"]) { items[i].bg = v }
            if let v = asBool(d["bgaudio"]) { items[i].bgaudio = v }
            if let v = asDouble(d["split"]) {
                items[i].split = max(0, v)
                if i == idx && mode == "playing" && v > pos { splitDone = -1 }
            }
            if d.keys.contains("loop") { items[i].loop = max(-1, min(99, Int(asDouble(d["loop"]) ?? 0))) }
            if d.keys.contains("submode") { let m = asString(d["submode"]) ?? ""; items[i].submode = ["file", "none", "forced", "full"].contains(m) ? m : nil
                if i == idx && mode == "playing" { langPending = true; langTries = 0 } }
            if (d.keys.contains("alang") || d.keys.contains("slang")) && i == idx && mode == "playing" { langPending = true; langTries = 0 }   // vale subito sul film in corso
            for k in ["alang", "slang", "text"] { if let v = d[k] { let s = String((asString(v) ?? "").prefix(100)); switch k { case "alang": items[i].alang = s; case "slang": items[i].slang = s; default: items[i].text = s } } }
        case "resetfile": resetFile(asInt(d["i"]) ?? -1)
        case "preset_save":   // salva lo sfondo/testo/durata dell'elemento i come preset (stesso nome = sostituisce)
            guard let i = asInt(d["i"]), items.indices.contains(i), let n = asString(d["name"]), !n.isEmpty else { throw DollyError(tr("indice fuori range")) }
            let it = items[i]; presets.removeAll { asString($0["name"]) == n }
            presets.append(["name": String(n.prefix(60)), "bg": it.bg, "bgaudio": it.bgaudio, "text": it.text, "secs": it.secs]); writePresets()
        case "preset_delete": presets.removeAll { asString($0["name"]) == asString(d["name"]) }; writePresets()
        case "preset_apply":
            guard let i = asInt(d["i"]), items.indices.contains(i), let p = presets.first(where: { asString($0["name"]) == asString(d["name"]) }) else { throw DollyError(tr("preset non trovato")) }
            items[i].bg = asString(p["bg"]) ?? ""; items[i].bgaudio = asBool(p["bgaudio"]) ?? false; items[i].text = asString(p["text"]) ?? ""; items[i].secs = asDouble(p["secs"]) ?? items[i].secs
        case "rename": name = String((asString(d["v"]) ?? "").prefix(60))
        case "pl_save":
            if let n = asString(d["name"]), !n.isEmpty { name = String(n.prefix(60)) }
            writeJSON(dump(), to: plPath(name))
        case "pl_load": try loadList(asString(d["name"]) ?? "")
        case "pl_delete": try? FileManager.default.removeItem(atPath: plPath(asString(d["name"]) ?? ""))
        case "pl_import": importM3U(asString(d["path"]) ?? "")
        default: break
        }
        save()
    }

    // MARK: stato e anteprima
    func state(local: Bool = false) -> [String: Any] {
        let now = nowT()
        var st: [String: Any] = [
            "ok": true, "name": name, "mode": mode, "idx": idx, "sel": sel, "next": next, "label": label,
            "left": (mode == "gap" || mode == "wait") && !(showingImage && items[idx].secs <= 0) ? max(0, (until - now) * 10).rounded() / 10 : 0.0, "err": err as Any? ?? NSNull(), "restarts": restarts,
            "auto": auto, "loop": loop, "defsub": defsub, "pid": Int(mpv.proc?.processIdentifier ?? 0), "defpre": defpre, "defpost": defpost, "resume": resume as Any? ?? NSNull(), "folder": folder,
            "items": items.map { i -> [String: Any] in
                ["kind": i.kind, "pre": i.pre as Any? ?? NSNull(), "post": i.post as Any? ?? NSNull(), "vol": i.vol as Any? ?? NSNull(), "alang": i.alang, "slang": i.slang,
                 "secs": i.secs, "text": i.text, "name": i.title, "ok": (i.kind != "film" && i.kind != "immagine") || FileManager.default.fileExists(atPath: i.path), "loop": i.loop, "split": i.split, "bg": i.bg, "bgaudio": i.bgaudio, "submode": i.submode as Any? ?? NSNull(),
                 "custom": i.kind == "film" && (fileSets[i.path] != nil || !i.alang.isEmpty || !i.slang.isEmpty || i.submode != nil || i.vol != nil), "memo": fileMemo(i.path)] },
            "presets": presets, "lib": videosIn(folder).map { Item(path: $0).title }, "saved": savedLists(),
            "playing": false, "pause": false, "time": 0.0, "dur": 0.0, "audio": [Any](), "sub": [Any](), "video": [Any](), "chapters": [Any](),
            "chapter": NSNull(), "ab": [NSNull(), NSNull()], "props": [String: Any](), "adevs": [Any](), "info": [String: Any]()]
        if local { st["paths"] = items.map { $0.path }; st["faded"] = fadeBase != nil }
        let extra = ["pause", "time-pos", "duration", "track-list", "chapter-list", "chapter", "ab-loop-a", "ab-loop-b", "video-params", "container-fps", "video-codec",
                     "audio-codec-name", "frame-drop-count", "decoder-frame-drop-count", "path", "audio-device-list"]
        let r: [String: Any]
        do { r = try mpv.get(extra + READ_PROPS) } catch { st["ok"] = false; st["err"] = trf("mpv non risponde: %@", "\(error)"); return st }
        let tl = r["track-list"] as? [[String: Any]] ?? []
        func tr(_ type: String) -> [[String: Any]] {
            tl.filter { $0["type"] as? String == type }.map { x in
                ["id": asInt(x["id"]) ?? 0, "t": trackLabel(x), "sel": asBool(x["selected"]) ?? false]
            }
        }
        let vp = r["video-params"] as? [String: Any] ?? [:]
        let chs = (r["chapter-list"] as? [[String: Any]] ?? []).enumerated().map { (i, c) in ["t": asString(c["title"]) ?? trf("Capitolo %d", i + 1), "s": asDouble(c["time"]) ?? 0] as [String: Any] }
        if local { st["mediaPath"] = r["path"] }
        st["playing"] = r["path"] != nil; st["pause"] = asBool(r["pause"]) ?? false; st["time"] = asDouble(r["time-pos"]) ?? 0.0; st["dur"] = asDouble(r["duration"]) ?? 0.0
        st["audio"] = tr("audio"); st["sub"] = tr("sub"); st["video"] = tr("video"); st["chapters"] = chs; st["chapter"] = r["chapter"] ?? NSNull()
        st["ab"] = [asDouble(r["ab-loop-a"]) as Any? ?? NSNull(), asDouble(r["ab-loop-b"]) as Any? ?? NSNull()]   // "no" quando non impostato
        var props: [String: Any] = [:]; for k in READ_PROPS { props[k] = r[k] ?? NSNull() }; st["props"] = props
        st["adevs"] = (r["audio-device-list"] as? [[String: Any]] ?? []).map { ["id": asString($0["name"]) ?? "", "t": asString($0["description"]) ?? asString($0["name"]) ?? ""] }
        st["info"] = ["res": vp.isEmpty ? "" : "\(asInt(vp["w"]) ?? 0)×\(asInt(vp["h"]) ?? 0)", "fps": r["container-fps"] ?? NSNull(), "vcodec": r["video-codec"] ?? NSNull(),
                      "acodec": r["audio-codec-name"] ?? NSNull(), "dropped": (asInt(r["frame-drop-count"]) ?? 0) + (asInt(r["decoder-frame-drop-count"]) ?? 0)]
        return st
    }
    private func stateData() -> Data { (try? JSONSerialization.data(withJSONObject: state())) ?? Data("{}".utf8) }
    private func publish() {
        guard let data = try? JSONSerialization.data(withJSONObject: state(local: true)) else { return }
        do { let s = try JSONDecoder().decode(Snap.self, from: data); DispatchQueue.main.async { self.snap = s; if self.selection.contains(where: { $0 >= s.items.count }) { self.selection = self.selection.filter { $0 < s.items.count } } } }
        catch { log("stato non leggibile dall'interfaccia:", error) }
    }
    private func refreshPreview() {
        guard previewOn, mode == "playing" || showingImage else { if previewImage != nil { DispatchQueue.main.async { self.previewImage = nil } }; return }
        let img = preview().flatMap { NSImage(data: $0) }
        DispatchQueue.main.async { self.previewImage = img }
    }
    func setPreview(_ on: Bool) { q.async { self.previewOn = on } }
    /// JPEG di ciò che si vede ora sullo schermo della sala (nil se è nero). In cache per ~0,45 s.
    private func preview() -> Data? {
        guard mode == "playing" || showingImage else { return nil }
        if nowT() - pvT < 0.45 { return pvData }
        let f = NSTemporaryDirectory() + "dolly-\(getpid())-preview.jpg"
        do { try mpv.ipc([["screenshot-to-file", f, "window"]], timeout: 8); pvData = try Data(contentsOf: URL(fileURLWithPath: f)) } catch { pvData = nil }
        pvT = nowT(); return pvData
    }

    // MARK: selezione nella scaletta (thread principale)
    /// Clic su una riga: semplice = solo quella; ⌘ = aggiunge/toglie; ⇧ = intervallo dall'ultima scelta (con ⌘ si aggiunge all'esistente).
    func tapSelect(_ i: Int, command: Bool, shift: Bool) {
        if shift, let a = selAnchor { let r = Set(min(a, i)...max(a, i)); selection = command ? selection.union(r) : r }
        else if command { if selection.contains(i) { selection.remove(i) } else { selection.insert(i) }; selAnchor = i }
        else { selection = [i]; selAnchor = i }
    }
    func selectAll() { selection = Set(snap.items.indices); selAnchor = snap.items.indices.first }
    /// Comando su un elemento che, se fa parte di una selezione di più, vale per tutti i selezionati.
    func sendItem(_ i: Int, _ f: [String: Any]) {
        let targets = selection.contains(i) && selection.count > 1 ? selection.sorted() : [i]
        for k in targets { var d = f; d["a"] = "setitem"; d["i"] = k; send(d) }
    }
    /// Toglie dalla scaletta gli elementi selezionati (o solo l'elemento i se non fa parte della selezione), dopo conferma.
    func removeSelected(or i: Int? = nil) {
        let t = i.map { selection.contains($0) ? selection.sorted() : [$0] } ?? selection.sorted()
        guard !t.isEmpty else { return }
        confirm(t.count == 1 ? tr("Togliere dalla scaletta?") : trf("Togliere %d elementi dalla scaletta?", t.count)) { self.selection = []; self.send(["a": "removemany", "indices": t]) }
    }
    /// Ripristina le impostazioni del file i (e degli altri selezionati, se fa parte della selezione), dopo conferma.
    func resetFileSettings(_ i: Int) {
        let t = selection.contains(i) && selection.count > 1 ? selection.sorted() : [i]
        confirm(tr("Ripristinare le impostazioni di questo file? Tornano quelle predefinite: tracce audio e sottotitoli, lingue, sincronia e volume. Neri, ripetizione e intervallo non cambiano."), ok: tr("Ripristina")) { for k in t { self.send(["a": "resetfile", "i": k]) } }
    }
    /// Sposta di una posizione ogni elemento selezionato (restano distanziati come sono; quelli già in cima/in fondo restano fermi).
    func moveSelection(_ dlt: Int) {
        let n = snap.items.count; var now = Set<Int>()
        for i in (dlt < 0 ? selection.sorted() : selection.sorted(by: >)) where (0..<n).contains(i) {
            let t = i + dlt
            if (0..<n).contains(t) && !now.contains(t) { send(["a": "move", "i": i, "d": dlt]); now.insert(t) } else { now.insert(i) }
        }
        selection = now; selAnchor = selection.min()
    }

    // MARK: ingressi pubblici (da qualunque thread)
    private var pubPending = false
    private func schedulePublish() {   // trascinando uno slider arrivano decine di comandi: l'istantanea si aggiorna una volta ogni ~0,05 s
        if pubPending { return }; pubPending = true
        q.asyncAfter(deadline: .now() + 0.05) { self.pubPending = false; self.publish() }
    }
    /// Mostra subito l'effetto di un comando semplice (l'interfaccia non aspetta il giro con mpv); l'istantanea vera lo conferma pochi ms dopo.
    private func optimistic(_ d: [String: Any]) {
        switch d["a"] as? String {
        case "set": if let k = d["p"] as? String { snap.props[k] = .from(d["v"]) }
        case "aid": if let v = asInt(d["v"]) { for i in snap.audio.indices { snap.audio[i].sel = snap.audio[i].id == v } }
        case "sid": let v = asInt(d["v"]); for i in snap.sub.indices { snap.sub[i].sel = snap.sub[i].id == v }
        case "defaults":
            if let v = d["auto"] as? Bool { snap.auto = v }
            if let v = d["loop"] as? Bool { snap.loop = v }
            if let v = d["defsub"] as? String { snap.defsub = v }
        default: break
        }
    }
    func send(_ d: [String: Any], done: ((String?) -> Void)? = nil) {
        if Thread.isMainThread { optimistic(d) } else { DispatchQueue.main.async { self.optimistic(d) } }
        q.async {
            var e: String?
            do { try self.act(d) } catch { e = "\(error)"; log(tr("errore comando"), d, error) }
            self.schedulePublish()
            if let done = done { DispatchQueue.main.async { done(e) } }
        }
    }
    func actSync(_ d: [String: Any]) -> String? {
        q.sync { do { try act(d); return nil } catch { log(tr("errore comando"), d, error); return "\(error)" } }
    }
    func stateSync() -> Data { q.sync { stateData() } }
    func previewSync() -> Data? { q.sync { preview() } }
    func shutdown() {
        q.sync { quitting = true; timer?.cancel(); mpv.kill(); caff?.terminate() }
    }
}
