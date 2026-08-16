import Foundation

@propertyWrapper
struct Pref<Value> {
    let key: String
    let fallback: Value

    var wrappedValue: Value {
        get { UserDefaults.standard.object(forKey: key) as? Value ?? fallback }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

enum Settings {
    @Pref(key: "AutoRehide", fallback: true)
    static var autoRehide: Bool

    @Pref(key: "RehideDelay", fallback: 10.0)
    static var rehideDelay: TimeInterval

    @Pref(key: "ShowDividers", fallback: true)
    static var showDividers: Bool

    @Pref(key: "AlwaysHiddenEnabled", fallback: false)
    static var alwaysHiddenEnabled: Bool

    @Pref(key: "DidOnboard", fallback: false)
    static var didOnboard: Bool

    /// Show hidden icons in a floating strip instead of expanding the menu bar.
    @Pref(key: "UseBar", fallback: false)
    static var useBar: Bool

    /// Identities that must stay in the visible section, for the display setup
    /// currently attached.
    ///
    /// nil means the list was never established — the current arrangement is
    /// adopted as the starting rule rather than hiding everything.
    @MainActor
    static var pinned: Set<String>? {
        get { ProfileStore.shared.active?.pinned }
        set { ProfileStore.shared.updateActivePinned(newValue) }
    }
}
