import SwiftUI

/// Deep-link action for jumping straight to Settings › App categories,
/// optionally pre-filling the app search box with a specific app name or
/// bundle identifier. Nil where there is no window to open Settings from.
private struct OpenAppCategoriesKey: EnvironmentKey {
    static let defaultValue: ((String?) -> Void)? = nil
}

/// Snapshot of a pending deep-link search into Settings › App categories.
struct AppCategorySearchRequest: Equatable {
    let id: UInt64
    let query: String
}

private struct AppCategorySearchRequestKey: EnvironmentKey {
    static let defaultValue: AppCategorySearchRequest? = nil
}

private struct AppCategorySearchSyncKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

/// Recently used applications derived by `MainWindowModel` from the store's
/// cached usage snapshot so `AppCategoriesView` can surface active apps first
/// without reading storage directly.
private struct RecentAppCategoryAppsKey: EnvironmentKey {
    static let defaultValue: [InstalledApplication] = []
}

extension EnvironmentValues {
    var openAppCategories: ((String?) -> Void)? {
        get { self[OpenAppCategoriesKey.self] }
        set { self[OpenAppCategoriesKey.self] = newValue }
    }

    var appCategorySearchRequest: AppCategorySearchRequest? {
        get { self[AppCategorySearchRequestKey.self] }
        set { self[AppCategorySearchRequestKey.self] = newValue }
    }

    var syncAppCategorySearch: ((String) -> Void)? {
        get { self[AppCategorySearchSyncKey.self] }
        set { self[AppCategorySearchSyncKey.self] = newValue }
    }

    var recentAppCategoryApps: [InstalledApplication] {
        get { self[RecentAppCategoryAppsKey.self] }
        set { self[RecentAppCategoryAppsKey.self] = newValue }
    }
}
