import Foundation

/// Where Tether keeps its files. Everything lives in one folder, `~/.tether`.
public struct TetherPaths: Sendable {
    public let home: URL

    public init(home: URL? = nil) {
        if let home {
            self.home = home
        } else if let env = ProcessInfo.processInfo.environment["TETHER_HOME"], !env.isEmpty {
            self.home = URL(fileURLWithPath: env)
        } else {
            self.home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tether")
        }
    }

    /// Hook events wait here, one file each, until the app reads them.
    public var events: URL { home.appendingPathComponent("events") }
    public var board: URL { home.appendingPathComponent("tasks.json") }
    public var hookScript: URL { home.appendingPathComponent("hook.sh") }
    public var backups: URL { home.appendingPathComponent("backups") }

    /// Events hold your prompts and Claude's tool output, so the folder is yours alone (0700).
    public func ensure() throws {
        try TetherPaths.makePrivateDirectory(home)
        try TetherPaths.makePrivateDirectory(events)
        // Files and folders left by an earlier version, which did not restrict them.
        let fm = FileManager.default
        if fm.fileExists(atPath: board.path) { TetherPaths.makePrivateFile(board) }
        if fm.fileExists(atPath: backups.path) {
            try TetherPaths.makePrivateDirectory(backups)
            for name in (try? fm.contentsOfDirectory(atPath: backups.path)) ?? [] {
                TetherPaths.makePrivateFile(backups.appendingPathComponent(name))
            }
        }
    }

    static func makePrivateDirectory(_ url: URL) throws {
        let fm = FileManager.default
        let ownerOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: ownerOnly)
        // Also tightens a folder made by an earlier version.
        try fm.setAttributes(ownerOnly, ofItemAtPath: url.path)
    }

    static func makePrivateFile(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - Board file

public enum BoardFile {
    public static func load(_ paths: TetherPaths) -> Board {
        guard let data = try? Data(contentsOf: paths.board) else { return Board() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let board = try? decoder.decode(Board.self, from: data) { return board }
        // Unreadable (for example written by a different version): keep it aside rather than lose it.
        let aside = paths.home.appendingPathComponent("tasks.unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: paths.board, to: aside)
        return Board()
    }

    public static func save(_ board: Board, _ paths: TetherPaths) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(board) else { return }
        try? paths.ensure()
        try? data.write(to: paths.board, options: .atomic)
        TetherPaths.makePrivateFile(paths.board)
    }
}

// MARK: - Event spool

public enum EventSpool {
    /// Reads and removes every waiting event, oldest first.
    public static func drain(_ paths: TetherPaths) -> [HookEvent] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.events.path) else { return [] }
        // File names start with the time the event fired: "<seconds.fraction>-<pid>.json".
        var files: [(name: String, stamp: Double)] = []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let prefix = name.split(separator: "-").first.map(String.init) ?? ""
            // A name outside any plausible time is treated as "now" rather than trusted.
            let stamp = Double(prefix) ?? 0
            files.append((name: name, stamp: (1_000_000_000...100_000_000_000).contains(stamp) ? stamp : 0))
        }
        files.sort { a, b in
            if a.stamp != b.stamp { return a.stamp < b.stamp }
            return a.name < b.name
        }

        var events: [HookEvent] = []
        for file in files {
            let url = paths.events.appendingPathComponent(file.name)
            let date = file.stamp > 0 ? Date(timeIntervalSince1970: file.stamp) : Date()
            if let data = try? Data(contentsOf: url) {
                let (header, json) = split(data)
                if var event = HookEvent(data: json, date: date) {
                    if let header { event.origin = SessionOrigin(header: header) }
                    events.append(event)
                }
            }
            try? fm.removeItem(at: url)
        }
        return events
    }
}

extension EventSpool {
    /// An event file is the hook's JSON, optionally preceded by one "#tether…" header line.
    static func split(_ data: Data) -> (header: String?, json: Data) {
        guard data.starts(with: Data("#tether".utf8)), let newline = data.firstIndex(of: 0x0A) else { return (nil, data) }
        let header = String(decoding: data[data.startIndex..<newline], as: UTF8.self)
        return (header, data[data.index(after: newline)...])
    }
}

// MARK: - Transcript

public enum TranscriptProbe {
    /// True when the last turn in a transcript tail is the "interrupted by user" marker.
    /// Claude Code fires no hook on interrupt, so this is how a stuck "working" task is noticed.
    public static func wasInterrupted(tail: String) -> Bool {
        for line in tail.split(whereSeparator: \.isNewline).reversed() {
            guard line.contains("\"type\":\"user\"") || line.contains("\"type\":\"assistant\"") else { continue }
            return line.contains("[Request interrupted by user")
        }
        return false
    }

    public static func wasInterrupted(transcriptPath: String) -> Bool {
        // The path comes from an event file. Only a plain .jsonl file is opened, so a pipe or
        // device named there can never stall the app.
        let type = (try? FileManager.default.attributesOfItem(atPath: transcriptPath))?[.type] as? FileAttributeType
        guard transcriptPath.hasSuffix(".jsonl"), type == .typeRegular,
              let handle = FileHandle(forReadingAtPath: transcriptPath) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 16 * 1024
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else { return false }
        return wasInterrupted(tail: String(decoding: data, as: UTF8.self))
    }
}

// MARK: - Hook installer

public enum HookError: LocalizedError {
    case settingsUnreadable(String)
    case unexpectedHooksShape(String)
    case backupFailed(String)

    public var errorDescription: String? {
        switch self {
        case .settingsUnreadable(let path):
            return "\(path) is not valid JSON, so Tether left it untouched. Fix the file and try again."
        case .unexpectedHooksShape(let path):
            return "The \"hooks\" section of \(path) is not in the shape Tether expects, so Tether left the file untouched."
        case .backupFailed(let reason):
            return "Tether could not back up your Claude settings (\(reason)), so it left them untouched."
        }
    }
}

/// Adds Tether's hook to Claude Code's settings, and removes it again.
public struct HookInstaller: Sendable {
    public static let events = [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
        "Notification", "Stop", "SessionEnd",
    ]

    public let paths: TetherPaths
    public let settingsURL: URL

    public init(paths: TetherPaths, settingsURL: URL? = nil) {
        self.paths = paths
        self.settingsURL = settingsURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    /// The shell command Claude Code runs for each event.
    public var command: String {
        "'" + paths.hookScript.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The script only copies the event it is handed into the spool. It prints nothing,
    /// so it can never add text to a Claude session, and it always exits 0.
    public static let script = #"""
    #!/bin/zsh -f
    # Tether: forwards Claude Code hook events to the Tether overlay.
    # Reads the event JSON from stdin and drops it into ./events. Prints nothing.
    # A header line in front of the JSON says where the session runs (which Claude
    # process, which app), so Tether can take you back to it.
    umask 077
    zmodload zsh/datetime 2>/dev/null
    dir="${0:A:h}/events"
    [[ -d "$dir" ]] || exit 0
    pending=("$dir"/*.json(N))
    (( ${#pending} > 3000 )) && exit 0
    tmp="$dir/.in-$$-$RANDOM"
    t=$'\t'
    {
      print -r -- "#tether${t}ppid=$PPID${t}entry=${CLAUDE_CODE_ENTRYPOINT:-}${t}host=${CLAUDE_CODE_HOST_SESSION_ID:-}${t}bundle=${__CFBundleIdentifier:-}"
      cat
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$dir/${EPOCHREALTIME:-$(date +%s)}-$$.json" 2>/dev/null
    exit 0

    """#

    public func writeScript() throws {
        try paths.ensure()
        let fm = FileManager.default
        if (try? String(contentsOf: paths.hookScript, encoding: .utf8)) == HookInstaller.script,
           fm.isExecutableFile(atPath: paths.hookScript.path) {
            return
        }
        // Written beside the real file and renamed over it, so a session firing the hook at
        // this moment always finds a complete, executable script.
        let staged = paths.home.appendingPathComponent(".hook.sh.new")
        try HookInstaller.script.write(to: staged, atomically: false, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staged.path)
        guard rename(staged.path, paths.hookScript.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// The `hooks` block Tether needs, on its own. Useful with `claude --settings`.
    public func hooksBlock() -> [String: Any] {
        var hooks: [String: Any] = [:]
        for event in HookInstaller.events { hooks[event] = [entry()] }
        return hooks
    }

    private func entry() -> [String: Any] {
        ["matcher": "", "hooks": [["type": "command", "command": command, "timeout": 5] as [String: Any]]]
    }

    private func isOurHook(_ hook: Any) -> Bool {
        ((hook as? [String: Any])?["command"] as? String) == command
    }

    private func isOurs(_ group: Any) -> Bool {
        ((group as? [String: Any])?["hooks"] as? [Any] ?? []).contains(where: isOurHook)
    }

    /// The file actually written. If settings.json is a symlink (dotfiles), the link is kept
    /// and its target is updated.
    private var settingsTarget: URL { settingsURL.resolvingSymlinksInPath() }

    private func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsTarget.path) else { return [:] }
        let data = try Data(contentsOf: settingsTarget)
        if data.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HookError.settingsUnreadable(settingsURL.path)
        }
        return object
    }

    /// How many settings backups are kept. Older ones are deleted, since a backup can hold
    /// whatever secrets your settings held at the time.
    static let backupsKept = 5

    private func writeSettings(_ settings: [String: Any]) throws {
        let fm = FileManager.default
        let target = settingsTarget
        if fm.fileExists(atPath: target.path) {
            // No backup, no write.
            do {
                try TetherPaths.makePrivateDirectory(paths.home)
                try TetherPaths.makePrivateDirectory(paths.backups)
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                var backup = paths.backups.appendingPathComponent("settings-\(stamp).json")
                if fm.fileExists(atPath: backup.path) {
                    backup = paths.backups.appendingPathComponent("settings-\(stamp)-\(UUID().uuidString.prefix(6)).json")
                }
                try fm.copyItem(at: target, to: backup)
                TetherPaths.makePrivateFile(backup)
            } catch {
                throw HookError.backupFailed(error.localizedDescription)
            }
            pruneBackups()
        } else {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let data = try JSONSerialization.data(
            withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: target, options: .atomic)
    }

    private func pruneBackups() {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: paths.backups.path)) ?? [])
            .filter { $0.hasPrefix("settings-") && $0.hasSuffix(".json") }
            .sorted()
        for name in names.dropLast(HookInstaller.backupsKept) {
            try? fm.removeItem(at: paths.backups.appendingPathComponent(name))
        }
    }

    /// The settings' `hooks` section, refusing shapes Tether would otherwise overwrite.
    private func hooksSection(of settings: [String: Any]) throws -> [String: Any] {
        guard let raw = settings["hooks"] else { return [:] }
        guard let hooks = raw as? [String: Any], hooks.values.allSatisfy({ $0 is [Any] }) else {
            throw HookError.unexpectedHooksShape(settingsURL.path)
        }
        return hooks
    }

    public func isInstalled() -> Bool {
        guard let hooks = (try? readSettings())?["hooks"] as? [String: Any] else { return false }
        return HookInstaller.events.allSatisfy { event in
            (hooks[event] as? [Any] ?? []).contains(where: isOurs)
        }
    }

    public func install() throws {
        try writeScript()
        var settings = try readSettings()
        var hooks = try hooksSection(of: settings)
        var changed = false
        for event in HookInstaller.events {
            var groups = hooks[event] as? [Any] ?? []
            if !groups.contains(where: isOurs) {
                groups.append(entry())
                hooks[event] = groups
                changed = true
            }
        }
        guard changed else { return }
        settings["hooks"] = hooks
        try writeSettings(settings)
    }

    public func uninstall() throws {
        var settings = try readSettings()
        var hooks = try hooksSection(of: settings)
        var changed = false
        for (event, value) in hooks {
            guard let groups = value as? [Any], groups.contains(where: isOurs) else { continue }
            changed = true
            // Take out only Tether's command. A group that also runs something else keeps it.
            let kept: [Any] = groups.compactMap { group in
                guard isOurs(group), var dict = group as? [String: Any] else { return group }
                let others = (dict["hooks"] as? [Any] ?? []).filter { !isOurHook($0) }
                guard !others.isEmpty else { return nil }
                dict["hooks"] = others
                return dict
            }
            if kept.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = kept }
        }
        guard changed else { return }
        if hooks.isEmpty { settings.removeValue(forKey: "hooks") } else { settings["hooks"] = hooks }
        try writeSettings(settings)
    }
}
