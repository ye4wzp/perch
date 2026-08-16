import AppKit

/// Repositions another app's menu bar item by synthesizing the ⌘-drag a user would
/// perform by hand.
///
/// The pointer never has to be over the item: the event's window fields are what
/// route it, so the mouse-down is issued from an off-screen point. Only the
/// mouse-up carries a real location, which is what decides where the item lands.
///
/// Posting straight to the session tap does not work — the window server ignores
/// it. Each event has to be handed off in a loop (see `relay`).
@MainActor
enum MenuBarItemMover {
    enum Destination {
        case leftOf(MenuBarItem)
        case rightOf(MenuBarItem)

        var target: MenuBarItem {
            switch self {
            case .leftOf(let item), .rightOf(let item): item
            }
        }
    }

    enum MoveError: LocalizedError {
        case notTrusted
        case notMovable(String)
        case modifiersPressed
        case staleItem
        case eventCreationFailed
        case timedOut
        case didNotMove

        var errorDescription: String? {
            switch self {
            case .notTrusted: "需要「辅助功能」权限才能移动图标"
            case .notMovable(let name): "「\(name)」被系统锁定，无法移动"
            case .modifiersPressed: "请先松开键盘修饰键"
            case .staleItem: "图标已消失，请重试"
            case .eventCreationFailed: "无法构造事件"
            case .timedOut: "事件未被系统接收"
            case .didNotMove: "图标未移动，可能被系统拒绝"
            }
        }
    }

    /// A point far outside any display. The mouse-down needs *a* location, but the
    /// window fields do the routing, so this keeps the real pointer out of it.
    private static let offscreen = CGPoint(x: 20_000, y: 20_000)

    /// Fields that identify one of our synthesized events when it comes back to us.
    private static let identifyingFields: [CGEventField] = [
        .eventSourceUserData,
        .mouseEventWindowUnderMousePointer,
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
        CGEventField(rawValue: 0x33)!,
    ]

    static func move(_ item: MenuBarItem, _ destination: Destination) async throws {
        guard Permissions.isAccessibilityTrusted else { throw MoveError.notTrusted }
        guard item.isMovable else { throw MoveError.notMovable(item.displayName) }
        guard NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
            throw MoveError.modifiersPressed
        }
        guard
            let startFrame = CGS.frame(of: item.windowID),
            let targetFrame = CGS.frame(of: destination.target.windowID)
        else {
            throw MoveError.staleItem
        }

        let endPoint = switch destination {
        case .leftOf: CGPoint(x: targetFrame.minX, y: targetFrame.midY)
        case .rightOf: CGPoint(x: targetFrame.maxX, y: targetFrame.midY)
        }

        guard
            let source = CGEventSource(stateID: .hidSystemState),
            let mouseDown = makeEvent(.leftMouseDown, at: offscreen, window: item.windowID,
                                      pid: item.ownerPID, command: true, source: source),
            // Addressed to the *target* item's window: that is how the window server
            // decides which slot the dragged item drops into.
            let mouseUp = makeEvent(.leftMouseUp, at: endPoint, window: destination.target.windowID,
                                    pid: item.ownerPID, command: false, source: source),
            let fallback = makeEvent(.leftMouseUp, at: CGPoint(x: startFrame.midX, y: startFrame.midY),
                                     window: item.windowID, pid: item.ownerPID, command: false, source: source)
        else {
            throw MoveError.eventCreationFailed
        }

        permitSynthesizedDrag()
        let pointer = CGEvent(source: nil)?.location

        do {
            try await relay(mouseDown, pid: item.ownerPID)
            // The item follows the drag before the drop; if it never moves, the
            // window server rejected the event and a mouse-up would strand it.
            try await waitForFrameChange(item.windowID, from: startFrame)
            try await relay(mouseUp, pid: item.ownerPID)
        } catch {
            try? await relay(fallback, pid: item.ownerPID)
            restore(pointer)
            throw error
        }
        restore(pointer)
    }

    /// Clicks an item where it currently sits.
    ///
    /// The pointer is deliberately left at the click point: warping it away can
    /// dismiss the menu that just opened.
    static func click(_ item: MenuBarItem, button: CGMouseButton = .left) async throws {
        guard Permissions.isAccessibilityTrusted else { throw MoveError.notTrusted }
        guard let frame = CGS.frame(of: item.windowID) else { throw MoveError.staleItem }

        let point = CGPoint(x: frame.midX, y: frame.midY)
        let types: (CGEventType, CGEventType) = button == .right
            ? (.rightMouseDown, .rightMouseUp)
            : (.leftMouseDown, .leftMouseUp)
        guard
            let source = CGEventSource(stateID: .hidSystemState),
            let down = makeEvent(types.0, at: point, window: item.windowID, pid: item.ownerPID,
                                 command: false, source: source, button: button, clickState: 1),
            let up = makeEvent(types.1, at: point, window: item.windowID, pid: item.ownerPID,
                               command: false, source: source, button: button, clickState: 1)
        else {
            throw MoveError.eventCreationFailed
        }

        permitSynthesizedDrag()
        try await relay(down, pid: item.ownerPID)
        try await relay(up, pid: item.ownerPID)
    }

    // MARK: - Delivery

    /// Hands an event to the target process the long way around.
    ///
    /// A null event is posted to the process and caught by a tap on that process,
    /// which posts the real event to the session tap; a second tap catches it there
    /// and posts it back to the process. Only events that complete this loop are
    /// acted on by the window server.
    private static func relay(_ event: CGEvent, pid: pid_t) async throws {
        guard let nullEvent = CGEvent(source: nil) else { throw MoveError.eventCreationFailed }
        let nullUserData = Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(nullEvent)))
        nullEvent.setIntegerValueField(.eventSourceUserData, value: nullUserData)

        var trigger: EventTap?
        var observer: EventTap?

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            let finish: (Error?) -> Void = { error in
                guard !resumed else { return }
                resumed = true
                trigger?.disable()
                observer?.disable()
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }

            trigger = EventTap(location: .pid(pid), options: .defaultTap, types: [.null]) { tap, _, received in
                guard received.getIntegerValueField(.eventSourceUserData) == nullUserData else { return }
                tap.disable()
                event.post(tap: .cgSessionEventTap)
            }
            observer = EventTap(location: .session, options: .listenOnly, types: [event.type]) { tap, _, received in
                guard tap.isEnabled, matches(received, event) else { return }
                tap.disable()
                event.postToPid(pid)
                finish(nil)
            }
            guard let trigger, let observer else {
                finish(MoveError.notTrusted)
                return
            }

            trigger.enable()
            observer.enable(timeout: .milliseconds(50)) { finish(MoveError.timedOut) }
            nullEvent.postToPid(pid)
        }
    }

    private static func matches(_ lhs: CGEvent, _ rhs: CGEvent) -> Bool {
        identifyingFields.allSatisfy { lhs.getIntegerValueField($0) == rhs.getIntegerValueField($0) }
    }

    // MARK: - Event construction

    private static func makeEvent(
        _ type: CGEventType,
        at location: CGPoint,
        window: CGWindowID,
        pid: pid_t,
        command: Bool,
        source: CGEventSource,
        button: CGMouseButton = .left,
        clickState: Int64? = nil
    ) -> CGEvent? {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: location, mouseButton: button) else {
            return nil
        }
        event.flags = command ? .maskCommand : []
        if let clickState {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.eventSourceUserData,
                                   value: Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(event))))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        if let windowIDField = CGEventField(rawValue: 0x33) {
            event.setIntegerValueField(windowIDField, value: Int64(window))
        }
        return event
    }

    /// Synthesized drags are filtered out by default during suppression states.
    private static func permitSynthesizedDrag() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let permitAll: CGEventFilterMask = [
            .permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents,
        ]
        source.localEventsSuppressionInterval = 0
        for state in [CGEventSuppressionState.eventSuppressionStateRemoteMouseDrag,
                      .eventSuppressionStateSuppressionInterval] {
            source.setLocalEventsFilterDuringSuppressionState(permitAll, state: state)
        }
    }

    // MARK: - Confirmation

    private static func waitForFrameChange(_ windowID: CGWindowID, from initial: CGRect) async throws {
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(5))
            if let current = CGS.frame(of: windowID), current != initial { return }
        }
        throw MoveError.didNotMove
    }

    private static func restore(_ location: CGPoint?) {
        guard let location else { return }
        CGWarpMouseCursorPosition(location)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
