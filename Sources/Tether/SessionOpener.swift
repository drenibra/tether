import AppKit
import Darwin
import TetherCore

/// Takes the user back to the Claude session behind a task.
///
/// A session in the Claude app opens through the app's own session link. A session in a
/// terminal brings that terminal app forward.
@MainActor
enum SessionOpener {
    static let claudeAppBundleID = "com.anthropic.claudefordesktop"

    /// The Claude app only accepts session ids of this shape in a link.
    private static let hostSessionPattern = #"^local_[A-Za-z0-9-]{1,64}$"#

    /// Opens the task's session. Returns what is now known about where the session lives
    /// (so the caller can remember it), or nil when the session could not be found.
    static func open(_ task: TaskItem) -> SessionOrigin? {
        var origin = task.origin ?? SessionOrigin()

        let inTerminal = origin.entrypoint != nil && origin.entrypoint != "claude-desktop"
            && origin.bundleID != claudeAppBundleID
        if inTerminal {
            guard let app = runningApp(pid: origin.appPID, bundleID: origin.bundleID) else { return nil }
            app.activate()
            return origin
        }

        // A Claude app session. If the hook never told us its id or profile (the task is older
        // than that feature, or the app was restarted), look it up in the app's session list.
        if !isValidHostID(origin.hostSessionID) || origin.dataDir == nil {
            if let found = findDesktopSession(claudeSessionID: task.sessionID, hostSessionID: origin.hostSessionID) {
                origin.hostSessionID = found.hostID
                origin.dataDir = found.dataDir
                origin.entrypoint = origin.entrypoint ?? "claude-desktop"
                origin.bundleID = origin.bundleID ?? claudeAppBundleID
            }
        }
        guard let id = origin.hostSessionID, isValidHostID(id),
              let url = URL(string: "claude://claude.ai/epitaxy/\(id)")
        else { return nil }

        if let app = claudeApp(for: origin) {
            origin.appPID = app.processIdentifier
            // Sent to that one process: with several Claude profiles open at once, a plain
            // "open this link" could land in a different profile's window.
            send(url, to: app.processIdentifier)
            app.activate()
        } else {
            NSWorkspace.shared.open(url)
        }
        return origin
    }

    private static func isValidHostID(_ id: String?) -> Bool {
        id?.range(of: hostSessionPattern, options: .regularExpression) != nil
    }

    // MARK: - Running apps

    private static func runningApp(pid: Int32?, bundleID: String?) -> NSRunningApplication? {
        if let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
           bundleID == nil || app.bundleIdentifier == bundleID {
            return app
        }
        guard let bundleID else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    /// The running Claude app that holds this session: the one using the same profile folder.
    private static func claudeApp(for origin: SessionOrigin) -> NSRunningApplication? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: claudeAppBundleID)
            .filter { !$0.isTerminated }
        if let dataDir = origin.dataDir,
           let match = running.first(where: { self.dataDir(ofClaudeApp: $0.processIdentifier) == dataDir }) {
            return match
        }
        if let pid = origin.appPID, let match = running.first(where: { $0.processIdentifier == pid }) {
            return match
        }
        return running.count == 1 ? running[0] : nil
    }

    /// Delivers a URL to one specific running app, the way the system does when a link is opened.
    private static func send(_ url: URL, to pid: pid_t) {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: url.absoluteString), forKeyword: keyDirectObject)
        if (try? event.sendEvent(options: [.noReply], timeout: 3)) == nil {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Claude app profiles and their session lists

    private static var appSupport: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    /// The profile folder a running Claude app uses. Each profile is a separate app instance
    /// started with `--user-data-dir=…`; without that it is the default folder.
    static func dataDir(ofClaudeApp pid: pid_t) -> String {
        let prefix = "--user-data-dir="
        if let argument = arguments(of: pid).first(where: { $0.hasPrefix(prefix) }) {
            return URL(fileURLWithPath: String(argument.dropFirst(prefix.count))).standardizedFileURL.path
        }
        return appSupport.appendingPathComponent("Claude").path
    }

    /// Finds a session in the Claude app's own session files, by the app's id for it or by the
    /// Claude Code session id the hook reports. Read-only.
    static func findDesktopSession(claudeSessionID: String?, hostSessionID: String?) -> (hostID: String, dataDir: String)? {
        let fm = FileManager.default
        var profiles = NSRunningApplication.runningApplications(withBundleIdentifier: claudeAppBundleID)
            .map { dataDir(ofClaudeApp: $0.processIdentifier) }
        let others = ((try? fm.contentsOfDirectory(atPath: appSupport.path)) ?? [])
            .filter { $0.hasPrefix("Claude") }
            .map { appSupport.appendingPathComponent($0).path }
        for path in others where !profiles.contains(path) { profiles.append(path) }

        for profile in profiles {
            let root = URL(fileURLWithPath: profile).appendingPathComponent("claude-code-sessions")
            guard let files = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
                let hostID = file.deletingPathExtension().lastPathComponent
                if let hostSessionID {
                    if hostID == hostSessionID { return (hostID, profile) }
                    continue
                }
                guard let claudeSessionID, let data = try? Data(contentsOf: file),
                      data.range(of: Data(claudeSessionID.utf8)) != nil,
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }
                let ids = [object["cliSessionId"], object["lastAssistantCliSessionId"]].compactMap { $0 as? String }
                if ids.contains(claudeSessionID), isValidHostID(hostID) { return (hostID, profile) }
            }
        }
        return nil
    }

    // MARK: - Processes

    private static var ownerCache: [pid_t: pid_t] = [:]

    /// The app (Claude, Terminal, an editor) that the given Claude Code process runs inside,
    /// found by walking up its parent processes.
    static func owningAppPID(of claudePID: pid_t) -> pid_t? {
        if let cached = ownerCache[claudePID] { return cached }
        var current = claudePID
        for _ in 0..<16 {
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy == .regular {
                ownerCache[claudePID] = current
                return current
            }
            guard let parent = parentPID(of: current), parent > 1 else { return nil }
            current = parent
        }
        return nil
    }

    private static var dataDirCache: [pid_t: String?] = [:]

    /// The Claude profile folder behind an app pid, or nil when that app is not the Claude app.
    static func claudeDataDir(ofApp pid: pid_t) -> String? {
        if let cached = dataDirCache[pid] { return cached }
        let isClaude = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == claudeAppBundleID
        let result: String? = isClaude ? dataDir(ofClaudeApp: pid) : nil
        dataDirCache[pid] = result
        return result
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// A process's command-line arguments, as the kernel reports them.
    private static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }

        // Layout: argument count, the executable path, padding zeros, then each argument.
        let count = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size, buffer[i] != 0 { i += 1 }
        while i < size, buffer[i] == 0 { i += 1 }
        var result: [String] = []
        while result.count < Int(count), i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            result.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return result
    }
}
