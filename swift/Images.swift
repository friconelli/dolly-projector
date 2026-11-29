import Foundation
import AppKit
import ImageIO
import CryptoKit

let IMAGE_EXT: Set<String> = ["jpg", "jpeg", "png", "gif", "bmp", "tif", "tiff", "heic", "heif", "webp", "avif", "jp2", "psd", "tga", "svg",
                              "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]
func isImagePath(_ p: String) -> Bool { IMAGE_EXT.contains((p as NSString).pathExtension.lowercased()) }

/// Prepara un'immagine per il proiettore. La decodifica la fa macOS (HEIC, RAW, PSD, SVG… che mpv non apre o apre male), applicando la rotazione scritta dalla fotocamera;
/// il risultato è un PNG sRGB su fondo nero, lungo al massimo 4096 punti, tenuto in cache. Le GIF passano così come sono (sono animate).
enum Images {
    static func prepare(_ path: String, cacheDir: String) throws -> String {
        if (path as NSString).pathExtension.lowercased() == "gif" { return path }
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        let key = "\(path)|\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(a?[.size] as? Int ?? 0)"
        let name = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".png"
        let out = cacheDir + "/" + name
        if FileManager.default.fileExists(atPath: out) { return out }
        let bad = DollyError(trf("immagine non leggibile: %@", (path as NSString).lastPathComponent))
        guard let img = decode(path), img.width > 0, img.height > 0,
              let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw bad }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(r); ctx.draw(img, in: r)
        try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        let tmp = out + ".tmp"
        guard let flat = ctx.makeImage(), let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: tmp) as CFURL, "public.png" as CFString, 1, nil) else { throw bad }
        CGImageDestinationAddImage(dst, flat, nil)
        guard CGImageDestinationFinalize(dst) else { throw bad }
        try FileManager.default.moveItem(atPath: tmp, toPath: out)
        return out
    }
    private static func decode(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() != "svg", let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096]
            if let i = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary) { return i }
        }
        guard let ns = NSImage(contentsOf: url), ns.size.width > 0, ns.size.height > 0 else { return nil }   // vettoriali (SVG): disegnati in grande (3840 punti sui monitor Retina)
        let k = 1920 / max(ns.size.width, ns.size.height)
        var r = CGRect(x: 0, y: 0, width: ns.size.width * k, height: ns.size.height * k)
        return ns.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }
}
