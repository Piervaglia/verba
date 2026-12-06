import ServiceManagement

/// Whether macOS opens Detta at login.
///
/// A dictation shortcut that only works after remembering to open an app is not one, and the
/// app has no window to notice the absence of. The state is read back from the system every
/// time instead of being stored: the user can also switch it off in System Settings › General ›
/// Login Items, and a copy kept here would go on saying yes.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
