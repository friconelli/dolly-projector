import Foundation

let VIDEO_EXT: Set<String> = ["mp4", "avi", "mkv", "mov"]   // formati video supportati (per le immagini vedi Images.swift)

/// Proprietà impostabili dal telecomando: nome -> (tipo, min, max). Tutto il resto viene rifiutato.
let PROPS: [String: (kind: Character, lo: Double, hi: Double)] = [
    "sub-font": ("s", 0, 0), "sub-font-size": ("f", 10, 150), "sub-color": ("s", 0, 0), "sub-border-color": ("s", 0, 0), "sub-border-size": ("f", 0, 15),
    "sub-back-color": ("s", 0, 0), "sub-shadow-offset": ("f", 0, 15), "sub-bold": ("b", 0, 0), "sub-italic": ("b", 0, 0), "sub-ass-override": ("s", 0, 0),
    "audio-device": ("s", 0, 0), "volume": ("f", 0, 130), "mute": ("b", 0, 0), "speed": ("f", 0.25, 4), "audio-delay": ("f", -10, 10), "sub-delay": ("f", -30, 30),
    "sub-scale": ("f", 0.3, 3), "sub-pos": ("f", 0, 100), "sub-visibility": ("b", 0, 0), "video-zoom": ("f", -1, 2), "video-pan-x": ("f", -1, 1),
    "video-pan-y": ("f", -1, 1), "panscan": ("f", 0, 1), "brightness": ("f", -100, 100), "contrast": ("f", -100, 100), "saturation": ("f", -100, 100),
    "gamma": ("f", -100, 100), "hue": ("f", -100, 100), "video-aspect-override": ("s", 0, 0), "deinterlace": ("b", 0, 0), "loop-file": ("s", 0, 0),
    "audio-channels": ("s", 0, 0), "ontop": ("b", 0, 0)]
let READ_PROPS = Array(PROPS.keys)

/// Elemento di scaletta: film (mp4/avi/mkv/mov o DCP) | immagine (per secs secondi, 0 = finché non si va avanti) | pausa (intervallo con testo e conto alla rovescia) | nero (schermo nero per N secondi, senza scritte).
struct Item: Equatable {
    var kind = "film"
    var path = ""
    var pre: Double? = nil
    var post: Double? = nil
    var vol: Double? = nil
    var alang = ""
    var slang = ""
    var secs = 600.0
    var text = ""
    var loop = 0            // ripetizioni di questo film: 0 nessuna, -1 all'infinito, N volte in più
    var bg = ""; var bgaudio = false   // sfondo dell'intervallo: immagine o video in loop (vuoto = nero), con o senza audio
    var split = 0.0         // secondi dall'inizio a cui il film si ferma per un intervallo (0 = nessuno); durata e testo sono secs/text
    var submode: String? = nil   // sottotitoli di questo film: nil = predefinito della scena; "file" | "none" | "forced" | "full"

    init(path: String = "", kind: String = "film", secs: Double = 600, text: String = "") { self.path = path; self.kind = kind; self.secs = secs; self.text = text }
    /// Elemento per un file aggiunto alla scaletta: film oppure immagine, secondo l'estensione.
    static func file(_ path: String) -> Item { isImagePath(path) ? Item(path: path, kind: "immagine", secs: 10) : Item(path: path) }
    init(dict d: [String: Any]) {
        kind = asString(d["kind"]) ?? "film"; path = asString(d["path"]) ?? ""
        pre = asDouble(d["pre"]); post = asDouble(d["post"]); vol = asDouble(d["vol"])
        alang = asString(d["alang"]) ?? ""; slang = asString(d["slang"]) ?? ""; secs = asDouble(d["secs"]) ?? 600; text = asString(d["text"]) ?? ""
        loop = asInt(d["loop"]) ?? 0; split = asDouble(d["split"]) ?? 0; bg = asString(d["bg"]) ?? ""; bgaudio = asBool(d["bgaudio"]) ?? false; submode = asString(d["submode"]).flatMap { $0.isEmpty ? nil : $0 }
    }
    var dict: [String: Any] {
        ["kind": kind, "path": path, "pre": pre as Any? ?? NSNull(), "post": post as Any? ?? NSNull(), "vol": vol as Any? ?? NSNull(),
         "alang": alang, "slang": slang, "secs": secs, "text": text, "loop": loop, "split": split, "bg": bg, "bgaudio": bgaudio, "submode": submode as Any? ?? NSNull()]
    }
    var title: String { kind == "pausa" ? (text.isEmpty ? tr("Pausa") : text) : kind == "nero" ? trf("Nero (%@ s)", secs == secs.rounded() ? String(Int(secs)) : String(secs)) : (Dcp.isCPLPath(path) ? Dcp.title(path) + ".dcp" : (path as NSString).lastPathComponent) }
}

/// I film di un percorso: un file video, un CPL di DCP, una cartella-DCP (un elemento per ogni versione del film) oppure una cartella di film (file e sottocartelle-DCP, in ordine di nome).
/// Con `images` vale anche un file immagine, e una cartella senza film dà le sue immagini (la libreria dei film resta di soli video: le locandine non finiscono in scaletta da sole).
func videosIn(_ path: String, images: Bool = false) -> [String] {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return [] }
    if isDir.boolValue {
        let dcp = Dcp.cpls(inFolder: path)
        if !dcp.isEmpty { return dcp }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
        var out: [String] = []
        for n in names where !n.hasPrefix(".") {
            let p = (path as NSString).appendingPathComponent(n); var d: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &d) else { continue }
            if d.boolValue { out += Dcp.cpls(inFolder: p) } else if VIDEO_EXT.contains((n as NSString).pathExtension.lowercased()) { out.append(p) }
        }
        if out.isEmpty && images { out = names.filter { !$0.hasPrefix(".") && isImagePath($0) }.map { (path as NSString).appendingPathComponent($0) } }
        return out
    }
    if Dcp.isCPLPath(path) { return Dcp.sniffCPL(path) ? [path] : [] }
    return VIDEO_EXT.contains((path as NSString).pathExtension.lowercased()) || (images && isImagePath(path)) ? [path] : []
}

/// Stato per l'interfaccia (decodificato dal JSON dello stato del motore).
struct Track: Decodable, Identifiable, Equatable { var id: Int; var t: String; var sel: Bool }
struct Chapter: Decodable, Equatable { var t: String; var s: Double }
struct AudioDev: Decodable, Equatable { var id: String; var t: String }
struct ItemState: Decodable, Equatable {
    var kind: String; var pre: Double?; var post: Double?; var vol: Double?; var alang: String; var slang: String; var secs: Double; var text: String; var name: String; var ok: Bool; var loop: Int; var split: Double? ; var bg: String?; var bgaudio: Bool?; var submode: String?; var custom: Bool?; var memo: String?   // custom: il file ha impostazioni proprie da poter ripristinare; memo: riassunto di quelle ricordate
    var label: String { kind == "film" || kind == "immagine" ? (name as NSString).deletingPathExtension : name }   // i nomi di pausa/nero possono contenere un punto
}
struct Resume: Decodable, Equatable { var idx: Int; var pos: Double }
struct Info: Decodable, Equatable { var res: String?; var fps: Double?; var vcodec: String?; var acodec: String?; var dropped: Int? }
struct Preset: Decodable, Equatable { var name: String; var bg: String; var bgaudio: Bool; var text: String; var secs: Double }
struct Snap: Decodable {
    var ok = true
    var name = tr("Scena"); var mode = "idle"; var idx = -1; var sel = 0; var next = -1; var label = ""; var left = 0.0
    var err: String?; var restarts = 0; var auto = true; var loop = false; var defpre = 0.0; var defpost = 0.0
    var resume: Resume?; var defsub = "file"; var pid = 0; var folder = ""; var items: [ItemState] = []; var lib: [String] = []; var saved: [String] = []; var presets: [Preset] = []
    var paths: [String]?
    var faded: Bool?
    var mediaPath: String?
    var playing = false; var pause = false; var time = 0.0; var dur = 0.0
    var audio: [Track] = []; var sub: [Track] = []; var video: [Track] = []; var chapters: [Chapter] = []; var chapter: Int?
    var ab: [Double?] = [nil, nil]; var props: [String: JSONValue] = [:]; var adevs: [AudioDev] = []; var info = Info()
    init() {}
    /// Sullo schermo c'è un'immagine della scaletta (l'intervallo a metà film non conta: lì l'elemento è un film).
    var showingImage: Bool { mode == "wait" && items.indices.contains(idx) && items[idx].kind == "immagine" }
    func p(_ k: String) -> JSONValue { props[k] ?? .null }
    func d(_ k: String, _ def: Double = 0) -> Double { props[k]?.d ?? def }
    func b(_ k: String) -> Bool { props[k]?.b ?? false }
    func s(_ k: String) -> String { props[k]?.s ?? "" }
}

/// Nuovo ordine (vecchi indici) dopo aver spostato un blocco di elementi, che mantengono l'ordine reciproco, subito dopo (after) o prima dell'elemento t. nil se non cambia nulla o se t fa parte del blocco.
func blockOrder(count: Int, chosen: Set<Int>, to t: Int, after: Bool) -> [Int]? {
    let ch = chosen.filter { (0..<count).contains($0) }
    guard !ch.isEmpty, (0..<count).contains(t), !ch.contains(t) else { return nil }
    let moved = ch.sorted(), rest = (0..<count).filter { !ch.contains($0) }
    let p = rest.filter { after ? $0 <= t : $0 < t }.count
    let order = Array(rest[..<p]) + moved + Array(rest[p...])
    return order == Array(0..<count) ? nil : order
}
