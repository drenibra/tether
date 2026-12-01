import AppKit
import SwiftUI

/// The overlay window: borderless, floats above other apps on every Space, and never
/// takes the app you are working in out of focus.
final class OverlayPanel: NSPanel {
    static weak var shared: OverlayPanel?
    private static let cornerRadius: CGFloat = 16

    init(store: BoardStore) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Theme.width, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)

        let root = OverlayRoot(onSize: { [weak self] size in self?.fit(size) }).environmentObject(store)
        let host = FirstMouseHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        contentView = effect

        restorePosition()
        NotificationCenter.default.addObserver(
            self, selector: #selector(savePosition), name: NSWindow.didMoveNotification, object: self)
        OverlayPanel.shared = self
    }

    // A text field inside the panel needs it to become key; the app itself stays in the background.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Resizes to the content, keeping the top edge where it is. Near the right side of the
    /// screen the right edge is kept too, so collapsing does not slide the panel sideways.
    private func fit(_ size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        var next = frame
        let top = next.maxY
        let right = next.maxX
        let anchorRight = (screen ?? NSScreen.main).map { next.midX > $0.visibleFrame.midX } ?? false
        next.size = NSSize(width: ceil(size.width), height: ceil(size.height))
        next.origin.y = top - next.height
        if anchorRight { next.origin.x = right - next.width }
        guard next != frame else { return }
        setFrame(next, display: true)
        invalidateShadow()
    }

    private func restorePosition() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "panelX") != nil {
            let origin = NSPoint(x: defaults.double(forKey: "panelX"), y: defaults.double(forKey: "panelTop") - frame.height)
            let candidate = NSRect(origin: origin, size: frame.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(candidate) }) {
                setFrameOrigin(origin)
                return
            }
        }
        // First launch: top-right corner of the main screen.
        if let visible = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: visible.maxX - frame.width - 20, y: visible.maxY - frame.height - 20))
        }
    }

    @objc private func savePosition() {
        UserDefaults.standard.set(Double(frame.minX), forKey: "panelX")
        UserDefaults.standard.set(Double(frame.maxY), forKey: "panelTop")
    }

    /// Whether the panel is lifted out of the desktops so it stays still while they switch.
    static var pinsToScreen: Bool {
        get { UserDefaults.standard.object(forKey: "pinToScreen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pinToScreen") }
    }

    /// Puts the panel on screen. Use this instead of `orderFront`.
    func show() {
        orderFrontRegardless()
        if OverlayPanel.pinsToScreen, ScreenPin.pin(self) { ScreenPin.keepMenusAbove() }
    }

    /// Hands the keyboard back to the app the user was typing in.
    func releaseKeyboard() {
        makeFirstResponder(nil)
        guard isKeyWindow else { return }
        orderOut(nil)
        show()
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Lets the first click on the overlay act straight away, without clicking once to "wake" it.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// An area that drags the window. A press that does not move counts as a click.
struct DragHandle: NSViewRepresentable {
    var onClick: (() -> Void)?

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onClick = onClick
    }

    final class HandleView: NSView {
        var onClick: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let start = event.locationInWindow
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp {
                    onClick?()
                    return
                }
                let point = next.locationInWindow
                if abs(point.x - start.x) > 3 || abs(point.y - start.y) > 3 {
                    window.performDrag(with: event)
                    return
                }
            }
        }
    }
}
