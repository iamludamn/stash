import AppKit
import ImageIO
@preconcurrency import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case missingDisplayID
    case displayNotFound(CGDirectDisplayID)

    var errorDescription: String? {
        switch self {
        case .missingDisplayID:
            return "找不到当前显示器 ID"
        case .displayNotFound(let id):
            return "ScreenCaptureKit 找不到显示器 \(id)"
        }
    }
}

/// Inherited from T3Shot (Capture.swift), stripped of T3/Perf dependencies.
/// Supports in-process ScreenCaptureKit fullscreen grab (with CLI fallback) and interactive region grab.
enum ScreenGrabber {
    enum Method: String, CaseIterable {
        case sck
        case cliTIFF = "cli-tiff"
        case cliPNG = "cli-png"
    }

    static var preferred: Method {
        getenv("STASH_CAPTURE").flatMap { Method(rawValue: String(cString: $0)) } ?? .sck
    }

    @MainActor
    static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    @MainActor
    static func screenUnderMouse() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) ?? NSScreen.main
    }

    // MARK: - ScreenCaptureKit

    private actor DisplayCache {
        var cache: [CGDirectDisplayID: SCDisplay] = [:]

        func display(_ id: CGDirectDisplayID) async throws -> SCDisplay {
            if let cached = cache[id] { return cached }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            cache = Dictionary(content.displays.map { ($0.displayID, $0) }, uniquingKeysWith: { a, _ in a })
            guard let found = cache[id] else { throw ScreenCaptureError.displayNotFound(id) }
            return found
        }

        func invalidate() {
            cache = [:]
        }
    }

    private static let displayCache = DisplayCache()

    static func screenConfigurationChanged() {
        Task { await displayCache.invalidate() }
    }

    static func prewarm() async {
        guard preferred == .sck else { return }
        let mainID: CGDirectDisplayID? = await MainActor.run {
            guard let screen = NSScreen.main else { return nil }
            return displayID(screen)
        }
        guard let id = mainID else { return }
        _ = try? await displayCache.display(id)
    }

    @MainActor
    static func grabFullscreenUnderMouse() async -> (image: NSImage, screen: NSScreen)? {
        guard let screen = screenUnderMouse() else { return nil }
        guard let cgImage = await grab(screen) else { return nil }
        return (nsImage(cgImage, screen: screen), screen)
    }

    @MainActor
    static func grabRegionInteractive() async -> (image: NSImage, screen: NSScreen?)? {
        let screen = screenUnderMouse()
        let tmp = NSTemporaryDirectory() + "stash-region-\(UUID().uuidString).png"
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let captured: CGImage? = await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-x", tmp]
            try? p.run()
            p.waitUntilExit()
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: tmp) as CFURL, nil) else {
                return nil
            }
            return CGImageSourceCreateImageAtIndex(
                src,
                0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            )
        }.value

        guard let cgImage = captured else { return nil }
        let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let img = NSImage(size: NSSize(width: Double(cgImage.width) / scale, height: Double(cgImage.height) / scale))
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = img.size
        img.addRepresentation(rep)
        return (img, screen)
    }

    static func grabSCK(displayID id: CGDirectDisplayID, pixelWidth: Int, pixelHeight: Int) async throws -> CGImage {
        let display = try await displayCache.display(id)
        let cfg = SCStreamConfiguration()
        cfg.width = pixelWidth
        cfg.height = pixelHeight
        cfg.showsCursor = false
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: []),
            configuration: cfg
        )
    }

    static func grabCLI(rectArg: String, format: String) async -> CGImage? {
        let tmp = NSTemporaryDirectory() + "stash-full-\(UUID().uuidString).\(format)"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        return await Task.detached { () -> CGImage? in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-t", format, "-R", rectArg, tmp]
            try? p.run()
            p.waitUntilExit()
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: tmp) as CFURL, nil) else {
                return nil
            }
            return CGImageSourceCreateImageAtIndex(
                src,
                0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            )
        }.value
    }

    @MainActor
    static func grab(_ screen: NSScreen, method: Method? = nil) async -> CGImage? {
        let id = displayID(screen)
        let scale = screen.backingScaleFactor
        let pw = Int((screen.frame.width * scale).rounded())
        let ph = Int((screen.frame.height * scale).rounded())
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let r = screen.frame
        let rectArg = "\(Int(r.minX)),\(Int(primaryHeight - r.maxY)),\(Int(r.width)),\(Int(r.height))"

        switch method ?? preferred {
        case .sck:
            if let id, let img = try? await grabSCK(displayID: id, pixelWidth: pw, pixelHeight: ph) {
                return img
            }
            return await grabCLI(rectArg: rectArg, format: "png")
        case .cliTIFF:
            return await grabCLI(rectArg: rectArg, format: "tiff")
        case .cliPNG:
            return await grabCLI(rectArg: rectArg, format: "png")
        }
    }

    @MainActor
    static func nsImage(_ cg: CGImage, screen: NSScreen) -> NSImage {
        let s = screen.backingScaleFactor
        let img = NSImage(size: NSSize(width: Double(cg.width) / s, height: Double(cg.height) / s))
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = img.size
        img.addRepresentation(rep)
        return img
    }
}
