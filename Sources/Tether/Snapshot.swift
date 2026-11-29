import AppKit
import SwiftUI
import TetherCore

/// Renders the overlay to a PNG with sample tasks, for checking the design without
/// touching the real board. The sample board is built from hook events, like the real one.
@MainActor
enum Snapshot {
    static func render(to path: String, collapsed: Bool, empty: Bool) {
        let store = BoardStore(paths: TetherPaths(home: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-snapshot")),
                               board: empty ? Board() : sampleBoard(), persists: false)
        store.collapsed = collapsed

        var size = CGSize(width: Theme.width, height: 200)
        let root = OverlayRoot(onSize: { size = $0 })
            .environmentObject(store)
            .background(Color(red: 0.13, green: 0.14, blue: 0.17))
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host

        // Two passes: the first lets the content report its size, the second draws at that size.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        window.setContentSize(NSSize(width: ceil(size.width), height: ceil(size.height)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("\(Int(size.width))x\(Int(size.height)) -> \(path)")
    }

    static func sampleBoard() -> Board {
        var board = Board()
        let now = Date()
        func event(_ name: String, _ session: String, ago: TimeInterval, cwd: String = "/Users/me/dev/storefront",
                   prompt: String? = nil, tool: String? = nil, input: [String: Any]? = nil) -> HookEvent {
            HookEvent(name: name, sessionID: session, date: now.addingTimeInterval(-ago), cwd: cwd,
                      prompt: prompt, toolName: tool, toolInput: input)
        }

        board.apply(event("UserPromptSubmit", "a", ago: 420, prompt: "fix the checkout total rounding bug"))
        board.apply(event("PostToolUse", "a", ago: 30, tool: "TodoWrite", input: ["todos": [
            ["content": "Reproduce the bug", "status": "completed"],
            ["content": "Fix rounding in cart totals", "status": "completed"],
            ["content": "Run the test suite", "status": "in_progress", "activeForm": "Running the test suite"],
            ["content": "Update changelog", "status": "pending"],
        ]]))

        board.apply(event("UserPromptSubmit", "b", ago: 260, cwd: "/Users/me/dev/api", prompt: "migrate the users table to the new schema"))
        board.apply(event("PermissionRequest", "b", ago: 95, cwd: "/Users/me/dev/api", tool: "Bash",
                          input: ["command": "npm run db:migrate", "description": "Run database migration"]))

        board.apply(event("UserPromptSubmit", "c", ago: 1500, cwd: "/Users/me/dev/docs", prompt: "write the onboarding guide for new hires"))
        board.apply(event("Stop", "c", ago: 540, cwd: "/Users/me/dev/docs"))

        board.tasks.append(TaskItem(title: "Reply to Sam about the invoice", now: now.addingTimeInterval(-3000)))
        board.tasks[0].isFocus = true

        var finished = TaskItem(title: "Book dentist", now: now.addingTimeInterval(-7000))
        finished.completedAt = now.addingTimeInterval(-3600)
        board.tasks.append(finished)
        return board
    }
}
