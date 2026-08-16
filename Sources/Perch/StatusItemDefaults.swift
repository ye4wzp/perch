import AppKit

/// AppKit persists each status item's position under a well-known user defaults key
/// derived from its autosave name. Reading and writing it lets us seed a default
/// position and survive AppKit clearing it when an item is removed.
enum StatusItemDefaults {
    static func preferredPosition(_ autosaveName: String) -> CGFloat? {
        UserDefaults.standard.object(forKey: key(autosaveName)) as? CGFloat
    }

    static func setPreferredPosition(_ value: CGFloat?, _ autosaveName: String) {
        UserDefaults.standard.set(value, forKey: key(autosaveName))
    }

    private static func key(_ autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }
}
