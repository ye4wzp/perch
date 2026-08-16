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
        ensureActiveExists()
    }

    /// Identifies the attached displays. Names alone are ambiguous with two
    /// identical monitors, so resolution is folded in.
    static var currentKey: String {
        let screens = NSScreen.screens.map {
            "\($0.localizedName)@\(Int($0.frame.width))x\(Int($0.frame.height))"
        }
        return screens.sorted().joined(separator: " + ")
    }

    static var currentName: String {
        let names = NSScreen.screens.map(\.localizedName)
        return names.isEmpty ? "未知显示器" : names.sorted().joined(separator: " + ")
    }

    /// Re-evaluates the current display setup. Returns true when the active
    /// profile changed, meaning the caller should re-apply the pinned list.
    @discardableResult
    func refreshActive() -> Bool {
        let key = Self.currentKey
        guard key != activeKey else { return false }
        activeKey = key
        ensureActiveExists()
        return true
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
}
