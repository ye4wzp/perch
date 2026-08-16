import CoreGraphics

// Private SkyLight/CoreGraphics entry points. These are the only reliable way to
// enumerate menu bar item windows: on macOS 26 the public CGWindowListCopyWindowInfo
// reports every status item as owned by Control Center (FB18327911).

typealias CGSConnectionID = Int32

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> CGSConnectionID

@_silgen_name("CGSGetWindowCount")
func CGSGetWindowCount(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetOnScreenWindowCount")
func CGSGetOnScreenWindowCount(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetProcessMenuBarWindowList")
func CGSGetProcessMenuBarWindowList(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetOnScreenWindowList")
func CGSGetOnScreenWindowList(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetScreenRectForWindow")
func CGSGetScreenRectForWindow(
    _ cid: CGSConnectionID,
    _ wid: CGWindowID,
    _ outRect: inout CGRect
) -> CGError

/// Swift-side wrappers. All frames are in CoreGraphics display coordinates
/// (top-left origin), which is also the coordinate space CGEvent uses.
enum CGS {
    static func menuBarWindowIDs(onScreenOnly: Bool) -> [CGWindowID] {
        let list = windowList(CGSGetProcessMenuBarWindowList, capacity: windowCount(CGSGetWindowCount))
        guard onScreenOnly else { return list }
        let onScreen = Set(windowList(CGSGetOnScreenWindowList, capacity: windowCount(CGSGetOnScreenWindowCount)))
        return list.filter(onScreen.contains)
    }

    static func frame(of windowID: CGWindowID) -> CGRect? {
        var rect = CGRect.zero
        guard CGSGetScreenRectForWindow(CGSMainConnectionID(), windowID, &rect) == .success else {
            return nil
        }
        return rect
    }

    private typealias CountFunction = (CGSConnectionID, CGSConnectionID, inout Int32) -> CGError
    private typealias ListFunction = (CGSConnectionID, CGSConnectionID, Int32, UnsafeMutablePointer<CGWindowID>, inout Int32) -> CGError

    private static func windowCount(_ function: CountFunction) -> Int {
        var count: Int32 = 0
        guard function(CGSMainConnectionID(), 0, &count) == .success else { return 0 }
        return Int(count)
    }

    private static func windowList(_ function: ListFunction, capacity: Int) -> [CGWindowID] {
        guard capacity > 0 else { return [] }
        var list = [CGWindowID](repeating: 0, count: capacity)
        var realCount: Int32 = 0
        let result = list.withUnsafeMutableBufferPointer { buffer in
            function(CGSMainConnectionID(), 0, Int32(capacity), buffer.baseAddress!, &realCount)
        }
        guard result == .success else { return [] }
        return Array(list[..<Int(realCount)])
    }
}
