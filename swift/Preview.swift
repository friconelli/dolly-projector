import SwiftUI
import AppKit
import AVFoundation
import ScreenCaptureKit
import CoreMedia

/// Anteprima fluida: cattura la finestra reale di mpv (quella che va sul proiettore) con ScreenCaptureKit e la mostra fino a 60 fotogrammi al secondo.
/// Serve il permesso "Registrazione schermo" di macOS; senza permesso (o se la cattura fallisce) l'interfaccia ripiega sull'anteprima a una immagine al secondo del motore.
final class LivePreview: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    enum Status: Equatable { case off, starting, live, noPermission, failed }
    @Published var status: Status = .off
    @Published private(set) var failure = ""
    @Published private(set) var fps = 0
    private var frameCount = 0
    private var lastReport = ProcessInfo.processInfo.systemUptime
    let layer = AVSampleBufferDisplayLayer()
    private let q = DispatchQueue(label: "dolly.preview", qos: .userInteractive)
    private var stream: SCStream?
    private var pid: Int32 = 0
    private var wantOn = false
    private var retryAt = Date.distantPast
    private var starting = false
    private var generation = 0

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect; layer.backgroundColor = NSColor.black.cgColor
    }

    /// Da chiamare ogni secondo (e quando cambiano pid o impostazione): avvia, riavvia o ferma la cattura secondo serve.
    func update(pid newPid: Int, enabled: Bool) {
        wantOn = enabled
        guard enabled, newPid > 0 else {
            if pid != 0 || stream != nil || starting { stop() }
            return
        }
        if Int32(newPid) != pid { stop(); pid = Int32(newPid) }
        guard stream == nil, !starting, Date() >= retryAt else { return }
        // Anche la sola enumerazione delle finestre può far comparire il dialogo di macOS.
        // Se l'accesso non risulta concesso, attendi il clic esplicito in regia.
        guard CGPreflightScreenCaptureAccess() else {
            if status != .noPermission { set(.noPermission) }
            return
        }
        start()
    }
    func requestPermission() {
        // ScreenCaptureKit gestisce direttamente l'autorizzazione, anche se il
        // controllo preliminare non ha riconosciuto un permesso già concesso.
        retry()
    }

    func retry() {
        guard wantOn, pid > 0, stream == nil, !starting else { return }
        start()
    }
    private func failed(_ error: Error) {
        let code = (error as NSError).code
        failure = "\(error.localizedDescription) (\(code))"
        retryAt = Date().addingTimeInterval(4)
        set(code == SCStreamError.userDeclined.rawValue ? .noPermission : .failed)
    }
    private func set(_ s: Status) { DispatchQueue.main.async { if self.status != s { self.status = s } } }
    private func stop() {
        generation += 1; retryAt = .distantPast
        let s = stream; stream = nil; pid = 0; starting = false
        if let s = s { Task { try? await s.stopCapture() } }
        layer.flushAndRemoveImage()
        set(wantOn ? .starting : .off)
    }
    private func start() {
        starting = true; fps = 0; set(.starting)
        let target = pid, token = generation
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard token == generation else { return }
                let wins = content.windows.filter { $0.owningApplication?.processID == target && $0.frame.width > 40 && $0.frame.height > 60 }
                guard let win = wins.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { throw DollyError("finestra del player non trovata") }
                let cfg = SCStreamConfiguration()
                let w = 960, h = max(2, Int(Double(w) * Double(win.frame.height) / Double(max(1, win.frame.width))) / 2 * 2)
                cfg.capturesAudio = false
                cfg.width = w; cfg.height = h; cfg.scalesToFit = true; cfg.showsCursor = false; cfg.queueDepth = 5
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60); cfg.pixelFormat = kCVPixelFormatType_32BGRA
                let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
                try await s.startCapture()
                if token != generation { try? await s.stopCapture(); return }   // nel frattempo è cambiato qualcosa
                stream = s; starting = false; set(.live)
            } catch {
                guard token == generation else { return }
                log("anteprima fluida non disponibile:", error)
                starting = false; failed(error)
            }
        }
    }

    // MARK: SCStreamOutput
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sb), CMSampleBufferGetNumSamples(sb) == 1 else { return }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let st = arr.first?[.status] as? Int, SCFrameStatus(rawValue: st) != .complete { return }   // solo fotogrammi completi
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(a) > 0 {   // mostra subito, senza orologio
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if layer.status == .failed { layer.flush() }
        guard layer.isReadyForMoreMediaData else { return }
        layer.enqueue(sb)
        frameCount += 1
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastReport >= 1 {
            let rate = Int((Double(frameCount) / (now - lastReport)).rounded())
            frameCount = 0; lastReport = now
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stream === s, self.fps != rate else { return }
                self.fps = rate
            }
        }
    }
    func stream(_ s: SCStream, didStopWithError error: Error) {
        log("anteprima fluida interrotta:", error)
        DispatchQueue.main.async { [self] in
            guard stream === s else { return }
            stream = nil; layer.flushAndRemoveImage()
            failed(error)
        }
    }
}

/// Vista che mostra il livello video della cattura.
struct LiveLayerView: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeNSView(context: Context) -> NSView { let v = NSView(); v.layer = layer; v.wantsLayer = true; return v }
    func updateNSView(_ v: NSView, context: Context) { if v.layer !== layer { v.layer = layer } }
}
