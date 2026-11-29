import AppKit
import TetherCore

// Everything Tether writes (tasks, settings backups) is readable by you alone.
umask(0o077)

let arguments = CommandLine.arguments

// Developer modes. Each does one thing and exits; none of them shows the overlay.
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    // Renders the overlay with sample tasks to a PNG.
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        Snapshot.render(to: arguments[i + 1], collapsed: arguments.contains("--collapsed"), empty: arguments.contains("--empty"))
    }
    exit(0)
}

if arguments.contains("--print-hooks") {
    // Writes the hook script and prints the settings block that points at it.
    let installer = HookInstaller(paths: TetherPaths())
    try installer.writeScript()
    let data = try JSONSerialization.data(
        withJSONObject: ["hooks": installer.hooksBlock()], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: data, as: UTF8.self))
    exit(0)
}

if let i = arguments.firstIndex(of: "--open"), i + 1 < arguments.count {
    // Asks the running overlay to open a session, as if its task had been clicked.
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name(TetherID.openRequest), object: arguments[i + 1], userInfo: nil, deliverImmediately: true)
    exit(0)
}

if arguments.contains("--drain") {
    // Applies waiting hook events to the saved board and prints the result.
    let paths = TetherPaths()
    var board = BoardFile.load(paths)
    let events = EventSpool.drain(paths)
    for event in events { board.apply(event) }
    BoardFile.save(board, paths)
    print("\(events.count) events: " + events.map(\.name).joined(separator: " "))
    for task in board.tasks {
        let progress = task.progress.map { " [\($0.done)/\($0.total)]" } ?? ""
        print("\(task.status.rawValue)\(progress)  \(task.title)\(task.detail.map { "  (\($0))" } ?? "")")
    }
    exit(0)
}

// The process starts on the main thread, which is where AppKit has to run.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
