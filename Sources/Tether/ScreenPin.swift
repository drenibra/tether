import AppKit

/// Keeps a window fixed on the screen while desktops (Spaces) slide underneath it.
///
/// A window that merely "joins all Spaces" is still drawn as part of each desktop, so during
/// the switch animation it slides out with one desktop and in with the next. No public window
/// setting changes that (tried: `.stationary`, `.transient`, a window level above the menu bar).
///
/// What works is the window server's own notion of a layer above the desktops: a private
/// Space that is always shown and that the user never switches. The window is moved into it
/// and so is no longer part of any desktop.
///
/// This uses private SkyLight functions, the same ones overlay apps use to draw above the
/// desktops. They are looked up at run time; if any is missing, `pin` returns false and the
/// window keeps behaving like an ordinary floating panel.
@MainActor
enum ScreenPin {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias SpaceCreateFn = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SpaceSetLevelFn = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpacesFn = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindowsFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32

    /// Desktops sit at level 0 and the lock screen at 300. Level 1 is above every desktop
    /// and below the lock screen, so tasks never show on a locked Mac.
    private static let layerLevel: Int32 = 1

    private struct Layer {
        let connection: Int32
        let space: UInt64
        let addWindows: AddWindowsFn
    }

    private static let layer: Layer? = {
        guard let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW) else {
            return nil
        }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(skyLight, name).map { unsafeBitCast($0, to: type) }
        }
        guard let mainConnection = symbol("SLSMainConnectionID", as: MainConnectionFn.self),
              let spaceCreate = symbol("SLSSpaceCreate", as: SpaceCreateFn.self),
              let setLevel = symbol("SLSSpaceSetAbsoluteLevel", as: SpaceSetLevelFn.self),
              let showSpaces = symbol("SLSShowSpaces", as: ShowSpacesFn.self),
              let addWindows = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindowsFn.self)
        else { return nil }

        let connection = mainConnection()
        let space = spaceCreate(connection, 1, nil)
        guard space != 0 else { return nil }
        _ = setLevel(connection, space, layerLevel)
        _ = showSpaces(connection, [NSNumber(value: space)] as CFArray)
        return Layer(connection: connection, space: space, addWindows: addWindows)
    }()

    /// Moves the window out of the desktops and into the screen-level layer.
    @discardableResult
    static func pin(_ window: NSWindow) -> Bool {
        guard let layer, window.windowNumber > 0 else { return false }
        // 7 = "all Spaces": remove the window from every desktop it is on.
        let result = layer.addWindows(layer.connection, layer.space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
        return result == 0
    }

    // MARK: - Menus

    // A menu opens in the ordinary desktop, and the overlay's layer is drawn above every
    // desktop. Left alone, a menu opened from the overlay would appear underneath it. So while
    // a menu is being tracked, its windows are moved into the layer as they appear.

    private static var menusOpen = 0
    private static var liftTimer: Timer?
    private static var lifted: Set<Int> = []

    /// Starts keeping this app's menus above the pinned overlay. Safe to call more than once.
    static func keepMenusAbove() {
        guard layer != nil, !watchingMenus else { return }
        watchingMenus = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { menuOpened() }
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { menuClosed() }
        }
    }

    private static var watchingMenus = false

    private static func menuOpened() {
        menusOpen += 1
        guard liftTimer == nil, OverlayPanel.pinsToScreen else { return }
        liftMenuWindows()
        // The menu's window shows up a moment after tracking begins, and submenus later still.
        // `.common` keeps the timer firing while the menu runs its own event loop.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { liftMenuWindows() }
        }
        RunLoop.main.add(timer, forMode: .common)
        liftTimer = timer
    }

    private static func menuClosed() {
        menusOpen = max(menusOpen - 1, 0)
        guard menusOpen == 0 else { return }
        liftTimer?.invalidate()
        liftTimer = nil
        lifted.removeAll()
    }

    private static func liftMenuWindows() {
        guard let layer else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let menuLevel = NSWindow.Level.popUpMenu.rawValue
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var fresh: [NSNumber] = []
        for window in onScreen {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == me,
                  let level = window[kCGWindowLayer as String] as? Int, level >= menuLevel,
                  let number = window[kCGWindowNumber as String] as? Int, !lifted.contains(number)
            else { continue }
            lifted.insert(number)
            fresh.append(NSNumber(value: number))
        }
        guard !fresh.isEmpty else { return }
        _ = layer.addWindows(layer.connection, layer.space, fresh as CFArray, 7)
    }
}
