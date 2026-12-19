import Foundation

/// How folders are shown, remembered per phone and folder like in Finder. Kept on the Mac only;
/// nothing is written to the phone. A folder without its own settings uses the defaults.
struct FolderView: Codable, Equatable {
    struct Sort: Codable, Equatable {
        var key: String
        var ascending: Bool
    }
    var view: String?     // ViewMode; nil = default
    var sort: Sort?       // nil = default
    var changed = Date()
}

@MainActor
enum FolderViews {
    private static let storeKey = "folderViews"
    private static let limit = 1000
    private static var all: [String: FolderView] = {
        guard let data = UserDefaults.standard.data(forKey: storeKey) else { return [:] }
        return (try? JSONDecoder().decode([String: FolderView].self, from: data)) ?? [:]
    }()

    private static func id(_ device: String, _ path: String) -> String { device + ":" + path }

    static func get(_ device: String, _ path: String) -> FolderView? { all[id(device, path)] }

    static func update(_ device: String, _ path: String, _ change: (inout FolderView) -> Void) {
        var v = all[id(device, path)] ?? FolderView()
        change(&v)
        v.changed = Date()
        all[id(device, path)] = v
        if all.count > limit {   // forget the folders changed longest ago
            for (k, _) in all.sorted(by: { $0.value.changed < $1.value.changed }).prefix(all.count - limit) { all[k] = nil }
        }
        save()
    }

    static func remove(_ device: String, _ path: String) {
        all[id(device, path)] = nil
        save()
    }

    private static func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: storeKey)
    }

    // MARK: Defaults for all other folders
    // List, by name, until the user picks “Use as Default View”. (Version 1.0 kept one last-used view for
    // everything under "viewMode", "sortKey" and "sortAscending"; that is not a default, so it is ignored.)

    static var defaultView: ViewMode {
        get { ViewMode(rawValue: UserDefaults.standard.string(forKey: "defaultView") ?? "") ?? .list }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "defaultView") }
    }

    static var defaultSort: (key: SortKey, ascending: Bool) {
        get {
            (SortKey(rawValue: UserDefaults.standard.string(forKey: "defaultSortKey") ?? "") ?? .name,
             UserDefaults.standard.object(forKey: "defaultSortAscending") as? Bool ?? true)
        }
        set {
            UserDefaults.standard.set(newValue.key.rawValue, forKey: "defaultSortKey")
            UserDefaults.standard.set(newValue.ascending, forKey: "defaultSortAscending")
        }
    }
}
