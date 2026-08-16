import AppKit
import CoreGraphics

/// Captures images of menu bar item windows.
///
/// ScreenCaptureKit cannot capture off-screen windows, and hidden items are exactly
/// that, so the deprecated CGWindowList API is the only one that works here. Calling
/// it through a protocol keeps the deprecation warning out of the build.
enum ScreenCapture {
    static func image(of windowID: CGWindowID) -> CGImage? {
        var pointer = UnsafeRawPointer(bitPattern: UInt(windowID))
        guard let array = CFArrayCreate(kCFAllocatorDefault, &pointer, 1, nil) else { return nil }
        return CGImage.windowListImage(from: .null, windowArray: array, imageOption: .bestResolution)
    }

    /// Captures each item at its on-screen size.
    ///
    /// Captured windows vary a lot in height — some carry twice the padding of
    /// others — so each is trimmed to a centred band no taller than the menu bar.
    static func images(for items: [MenuBarItem], scale: CGFloat) -> [CGWindowID: NSImage] {
        let band = Int(NSStatusBar.system.thickness * scale)
        var result: [CGWindowID: NSImage] = [:]
        for item in items {
            guard let captured = image(of: item.windowID) else { continue }
            let height = min(captured.height, band)
            let trimmed = captured.cropping(to: CGRect(
                x: 0,
                y: (captured.height - height) / 2,
                width: captured.width,
                height: height
            )) ?? captured
            let size = CGSize(width: CGFloat(trimmed.width) / scale, height: CGFloat(trimmed.height) / scale)
            result[item.windowID] = NSImage(cgImage: trimmed, size: size)
        }
        return result
    }
}

private protocol WindowListImage {
    init?(windowListFromArrayScreenBounds: CGRect, windowArray: CFArray, imageOption: CGWindowImageOption)
}

private extension WindowListImage {
    static func windowListImage(from bounds: CGRect, windowArray: CFArray, imageOption: CGWindowImageOption) -> Self? {
        Self(windowListFromArrayScreenBounds: bounds, windowArray: windowArray, imageOption: imageOption)
    }
}

extension CGImage: WindowListImage { }
