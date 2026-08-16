import CoreGraphics
import Foundation

/// A CGEvent tap attached to the current run loop.
///
/// While enabled, a tap keeps itself alive in `active` — the C callback holds only
/// an unretained pointer, so nothing else guarantees its lifetime.
final class EventTap {
    enum Location {
        case session
        case pid(pid_t)
    }

    typealias Handler = (EventTap, CGEventType, CGEvent) -> Void

    private static var active: [ObjectIdentifier: EventTap] = [:]

    private var machPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let handler: Handler
    private var timeout: DispatchWorkItem?
    private(set) var isEnabled = false

    init?(location: Location, options: CGEventTapOptions, types: [CGEventType], handler: @escaping Handler) {
        self.handler = handler

        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            if let userInfo {
                Unmanaged<EventTap>.fromOpaque(userInfo).takeUnretainedValue().dispatch(type, event)
            }
            return nil // The taps here are synchronization points; nothing is forwarded.
        }
        let info = Unmanaged.passUnretained(self).toOpaque()

        let port: CFMachPort? = switch location {
        case .session:
            CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: options,
                eventsOfInterest: mask, callback: callback, userInfo: info
            )
        case .pid(let pid):
            CGEvent.tapCreateForPid(
                pid: pid, place: .tailAppendEventTap, options: options,
                eventsOfInterest: mask, callback: callback, userInfo: info
            )
        }
        guard
            let port,
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        else {
            return nil
        }
        self.machPort = port
        self.runLoopSource = source
    }

    func enable(timeout interval: DispatchTimeInterval? = nil, onTimeout: (() -> Void)? = nil) {
        guard !isEnabled, let machPort, let runLoopSource else { return }
        isEnabled = true
        Self.active[ObjectIdentifier(self)] = self
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: machPort, enable: true)

        guard let interval, let onTimeout else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, isEnabled else { return }
            onTimeout()
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
    }

    func disable() {
        guard isEnabled, let machPort, let runLoopSource else { return }
        isEnabled = false
        timeout?.cancel()
        timeout = nil
        CGEvent.tapEnable(tap: machPort, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        Self.active[ObjectIdentifier(self)] = nil
    }

    private func dispatch(_ type: CGEventType, _ event: CGEvent) {
        // The system disables a tap that is too slow; re-arm instead of dying.
        if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
            if let machPort { CGEvent.tapEnable(tap: machPort, enable: true) }
            return
        }
        handler(self, type, event)
    }
}
