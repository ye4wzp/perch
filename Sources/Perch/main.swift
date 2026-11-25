import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Runs an async block with a live run loop, which the event taps require.
func runToCompletion(_ body: @escaping @MainActor () async -> Void) {
    var finished = false
    Task { @MainActor in
        await body()
        finished = true
    }
    while !finished {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
}

let arguments = CommandLine.arguments

if arguments.contains("--probe-sensors") {
    MetricsEngine.runDiagnosticProbe()
    exit(0)
}

if arguments.contains("--dump-items") {
    let items = MenuBarItem.all()
    print("菜单栏图标 \(items.count) 个（左 → 右）")
    print("windowID  app                          title                     frame")
    for item in items {
        print(String(
            format: "%-8u %-28@ %-24@ x=%.0f…%.0f w=%.0f",
            item.windowID,
            item.displayName as NSString,
            (item.title ?? "-") as NSString,
            item.frame.minX, item.frame.maxX, item.frame.width
        ))
    }
    print("\n权限：辅助功能 \(Permissions.isAccessibilityTrusted ? "已授予" : "未授予（无法移动图标）")"
          + " / 屏幕录制 \(Permissions.isScreenRecordingTrusted ? "已授予" : "未授予（title 为空）")")
    exit(0)
}

// Captures every icon, including the off-screen ones, and writes a strip to disk.
if let flag = arguments.firstIndex(of: "--capture-test"), flag + 1 < arguments.count {
    let items = MenuBarItem.all().filter { !$0.isOwnedByPerch }
    let captured = items.compactMap { item in ScreenCapture.image(of: item.windowID).map { (item, $0) } }
    print("捕获 \(captured.count)/\(items.count) 个图标")
    for (item, image) in captured {
        print("  \(item.displayName)  \(image.width)×\(image.height)  x=\(Int(item.frame.minX))")
    }

    let width = captured.reduce(0) { $0 + $1.1.width }
    let height = captured.map(\.1.height).max() ?? 0
    guard
        width > 0,
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        exit(1)
    }
    var x = 0
    for (_, image) in captured {
        context.draw(image, in: CGRect(x: x, y: 0, width: image.width, height: image.height))
        x += image.width
    }
    let url = URL(fileURLWithPath: arguments[flag + 1])
    if
        let strip = context.makeImage(),
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    {
        CGImageDestinationAddImage(destination, strip, nil)
        CGImageDestinationFinalize(destination)
        print("已写入 \(url.path)")
    }
    exit(0)
}

// --move <图标> left|right <目标图标>
// Names match a window title (HItem, SItem, WiFi) or an app name (电池, 微信).
// Pinning an icon to the visible section is `--move 电池 right HItem`.
if
    let flag = arguments.firstIndex(of: "--move"),
    flag + 3 < arguments.count,
    ["left", "right"].contains(arguments[flag + 2])
{
    let (name, side, targetName) = (arguments[flag + 1], arguments[flag + 2], arguments[flag + 3])
    runToCompletion {
        let items = MenuBarItem.all()
        func find(_ name: String) -> MenuBarItem? {
            items.first { $0.title == name }
                ?? items.first { $0.displayName.localizedCaseInsensitiveContains(name) }
        }
        guard let item = find(name) else { return print("没有匹配「\(name)」的图标") }
        guard let target = find(targetName) else { return print("没有匹配「\(targetName)」的图标") }
        do {
            try await MenuBarItemMover.move(item, side == "left" ? .leftOf(target) : .rightOf(target))
            print("已把「\(item.displayName)」移到「\(target.displayName)」\(side == "left" ? "左" : "右")边")
        } catch {
            print("失败：\(error.localizedDescription)")
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
