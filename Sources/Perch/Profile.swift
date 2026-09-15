import AppKit

/// A pinned list bound to one display configuration.
///
/// `pinned` stays nil until the arrangement is adopted, which is what makes a
/// freshly connected setup inherit whatever the user already had rather than
/// being swept clean.
struct Profile: Codable, Identifiable {
    let key: String
    var name: String
    var pinned: Set<String>?

    var id: String { key }
}

/// Stores one profile per display configuration and tracks which one is current.
@MainActor
final class ProfileStore {
    static let shared = ProfileStore()

    private(set) var profiles: [Profile] = []
    private(set) var activeKey: String

    var active: Profile? {
        profiles.first { $0.key == activeKey }
    }

    private init() {
        activeKey = Self.currentKey
        load()
        migrateLegacyListIfNeeded()
        migrateResolutionKeysIfNeeded()
        ensureActiveExists()
    }

    /// Identifies the attached displays by hardware UUID, so the key survives
    /// scaling changes and tells two identical monitors apart.
    static var currentKey: String {
        NSScreen.screens.compactMap(\.displayUUID).sorted().joined(separator: " + ")
    }

    static let placeholderName = "未知显示器"

    /// A display that was just plugged in may not have reported its name yet.
    static var currentName: String {
        let names = NSScreen.screens.map(\.localizedName).filter { !$0.isEmpty }
        return names.isEmpty ? placeholderName : names.sorted().joined(separator: " + ")
    }

    /// Re-evaluates the current display setup. Returns true when the active
    /// profile changed, meaning the caller should re-apply the pinned list.
    @discardableResult
    func refreshActive() -> Bool {
        let key = Self.currentKey
        let changed = key != activeKey
        activeKey = key
        ensureActiveExists()
        if let index = profiles.firstIndex(where: { $0.key == key }),
           profiles[index].name == Self.placeholderName, Self.currentName != Self.placeholderName {
            profiles[index].name = Self.currentName
            save()
        }
        return changed
    }

    func updateActivePinned(_ pinned: Set<String>?) {
        guard let index = profiles.firstIndex(where: { $0.key == activeKey }) else { return }
        profiles[index].pinned = pinned
        save()
    }

    func remove(key: String) {
        guard key != activeKey else { return }
        profiles.removeAll { $0.key == key }
        save()
    }

    func rename(key: String, to name: String) {
        guard let index = profiles.firstIndex(where: { $0.key == key }) else { return }
        profiles[index].name = name
        save()
    }

    // MARK: - Persistence

    private static let storageKey = "Profiles"
    private static let legacyKey = "PinnedItems"

    private func ensureActiveExists() {
        guard active == nil else { return }
        profiles.append(Profile(key: activeKey, name: Self.currentName, pinned: nil))
        save()
    }

    private func load() {
        guard
            let data = UserDefaults.standard.data(forKey: Self.storageKey),
            let decoded = try? JSONDecoder().decode([Profile].self, from: data)
        else {
            return
        }
        profiles = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    /// Carries the single pre-profiles list into a profile for the setup the user
    /// built it on, so upgrading does not rearrange their menu bar.
    private func migrateLegacyListIfNeeded() {
        guard
            UserDefaults.standard.data(forKey: Self.storageKey) == nil,
            let legacy = UserDefaults.standard.object(forKey: Self.legacyKey) as? [String]
        else {
            return
        }
        profiles = [Profile(key: activeKey, name: Self.currentName, pinned: Set(legacy))]
        save()
        UserDefaults.standard.removeObject(forKey: Self.legacyKey)
    }

    /// Keys used to be `name@WxH` per screen, which spawned a new profile on every
    /// scaling change. The current setup's list moves to its UUID key; the rest go.
    private func migrateResolutionKeysIfNeeded() {
        guard profiles.contains(where: { $0.key.contains("@") }) else { return }
        let carried = profiles.first { $0.key.contains("@") && $0.name == Self.currentName }
        profiles.removeAll { $0.key.contains("@") }
        if let carried, active == nil {
            profiles.append(Profile(key: activeKey, name: carried.name, pinned: carried.pinned))
        }
        save()
    }
}

private extension NSScreen {
    var displayUUID: String? {
        guard
            let displayID = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
