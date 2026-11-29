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
}
