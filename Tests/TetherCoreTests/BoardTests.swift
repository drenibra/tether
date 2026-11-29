import XCTest
@testable import TetherCore

final class BoardTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ name: String, _ session: String = "s1", at seconds: TimeInterval = 0,
                       prompt: String? = nil, title: String? = nil, tool: String? = nil,
                       input: [String: Any]? = nil, response: Any? = nil, message: String? = nil,
                       type: String? = nil, agent: String? = nil) -> HookEvent {
        HookEvent(name: name, sessionID: session, date: t0.addingTimeInterval(seconds), cwd: "/Users/me/dev/shop",
                  prompt: prompt, sessionTitle: title, toolName: tool, toolInput: input, toolResponse: response,
                  message: message, notificationType: type, agentID: agent)
    }

    func testPromptCreatesTaskAndStopFinishesIt() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "  fix the   login bug\nmore detail"))
        XCTAssertEqual(board.tasks.count, 1)
        XCTAssertEqual(board.tasks[0].title, "Fix the login bug")
        XCTAssertEqual(board.tasks[0].status, .working)
        XCTAssertEqual(board.tasks[0].project, "shop")

        let effect = board.apply(event("Stop", at: 30))
        XCTAssertEqual(board.tasks[0].status, .finished)
        XCTAssertEqual(effect, .finished(board.tasks[0].id))

        // A second prompt in the same session reuses the task.
        board.apply(event("UserPromptSubmit", at: 60, prompt: "now add tests"))
        XCTAssertEqual(board.tasks.count, 1)
        XCTAssertEqual(board.tasks[0].status, .working)
        XCTAssertEqual(board.tasks[0].title, "Fix the login bug")
    }

    func testEventsBeforeAnyPromptDoNotCreateTasks() {
        var board = Board()
        board.apply(event("PreToolUse", tool: "Bash"))
        board.apply(event("Stop"))
        XCTAssertTrue(board.tasks.isEmpty)
    }

    func testSessionTitleReplacesPromptTitleUnlessRenamed() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "hey can you look at this"))
        board.apply(event("UserPromptSubmit", at: 10, prompt: "go on", title: "Checkout rounding fix"))
        XCTAssertEqual(board.tasks[0].title, "Checkout rounding fix")

        board.tasks[0].title = "Mine"
        board.tasks[0].titleEdited = true
        board.apply(event("UserPromptSubmit", at: 20, prompt: "again", title: "Something else"))
        XCTAssertEqual(board.tasks[0].title, "Mine")
    }

    func testPermissionRequestNeedsInputUntilThatToolRuns() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "migrate"))
        board.apply(event("PreToolUse", at: 1, tool: "Bash"))
        let effect = board.apply(event("PermissionRequest", at: 1.1, tool: "Bash",
                                       input: ["command": "npm run migrate", "description": "Run migration"]))
        XCTAssertEqual(effect, .needsInput(board.tasks[0].id))
        XCTAssertEqual(board.tasks[0].status, .needsInput)
        XCTAssertEqual(board.tasks[0].detail, "Wants to run: Run migration")

        // Another tool from the same batch starting or finishing must not hide the request.
        board.apply(event("PreToolUse", at: 1.2, tool: "Read"))
        board.apply(event("PostToolUse", at: 1.5, tool: "Read"))
        XCTAssertEqual(board.tasks[0].status, .needsInput)

        // The later permission notification keeps the specific wording.
        board.apply(event("Notification", at: 7, message: "Claude needs your permission to use Bash", type: "permission_prompt"))
        XCTAssertEqual(board.tasks[0].detail, "Wants to run: Run migration")

        board.apply(event("PostToolUse", at: 20, tool: "Bash"))
        XCTAssertEqual(board.tasks[0].status, .working)
        XCTAssertNil(board.tasks[0].detail)
    }

    func testDeniedPermissionClearsOnNextActivity() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "x"))
        board.apply(event("PermissionRequest", at: 1, tool: "Bash", input: ["command": "rm -rf build"]))
        board.apply(event("PreToolUse", at: 30, tool: "Read"))
        XCTAssertEqual(board.tasks[0].status, .working)
    }

    func testQuestionAndIdleNotifications() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "x"))
        board.apply(event("PreToolUse", at: 1, tool: "AskUserQuestion", input: ["questions": [["question": "Which database?"]]]))
        XCTAssertEqual(board.tasks[0].status, .needsInput)
        XCTAssertEqual(board.tasks[0].detail, "Which database?")
        board.apply(event("PostToolUse", at: 40, tool: "AskUserQuestion"))
        XCTAssertEqual(board.tasks[0].status, .working)

        board.apply(event("Stop", at: 50))
        board.apply(event("Notification", at: 120, message: "Claude is waiting for your input", type: "idle_prompt"))
        XCTAssertEqual(board.tasks[0].status, .finished)
    }

    func testUnlinkedSessionIsIgnored() {
        var board = Board()
        board.unlinkedSessions = ["s1"]
        board.apply(event("UserPromptSubmit", prompt: "x"))
        XCTAssertTrue(board.tasks.isEmpty)
    }

    func testAutoLinkOffKeepsNewSessionsOut() {
        var board = Board()
        board.apply(event("UserPromptSubmit", "old", prompt: "kept"))
        board.autoLink = false
        board.apply(event("UserPromptSubmit", "new", prompt: "not added"))
        board.apply(event("Stop", "old", at: 5))
        XCTAssertEqual(board.tasks.map(\.title), ["Kept"])
        XCTAssertEqual(board.tasks[0].status, .finished)
    }

    func testTickedOffTaskReopensOnlyOnNewPrompt() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "x"))
        board.tasks[0].completedAt = t0.addingTimeInterval(5)
        board.apply(event("PostToolUse", at: 6, tool: "Bash"))
        board.apply(event("Stop", at: 7))
        XCTAssertNotNil(board.tasks[0].completedAt)
        XCTAssertEqual(board.tasks[0].status, .working)

        board.apply(event("UserPromptSubmit", at: 60, prompt: "one more thing"))
        XCTAssertNil(board.tasks[0].completedAt)
    }

    func testTodoWriteDrivesProgress() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "x"))
        board.apply(event("PostToolUse", at: 1, tool: "TodoWrite", input: ["todos": [
            ["content": "A", "status": "completed"],
            ["content": "B", "status": "in_progress", "activeForm": "Doing B"],
            ["content": "C", "status": "pending"],
        ]]))
        XCTAssertEqual(board.tasks[0].progress?.done, 1)
        XCTAssertEqual(board.tasks[0].progress?.total, 3)
        XCTAssertEqual(board.tasks[0].activeStep, "Doing B")

        // A subagent's own list does not replace the session's.
        board.apply(event("PostToolUse", at: 2, tool: "TodoWrite", input: ["todos": [["content": "Z", "status": "pending"]]], agent: "sub"))
        XCTAssertEqual(board.tasks[0].progress?.total, 3)
    }

    func testDesktopPlanAndWrapUp() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "x"))
        board.apply(event("PostToolUse", at: 1, tool: "mcp__ccd_turn__update_plan", input: ["items": [
            ["content": "Look", "status": "in_progress"],
            ["content": "Build", "status": "pending"],
            ["content": "Test", "status": "pending"],
        ]]))
        board.apply(event("PostToolUse", at: 2, tool: "mcp__ccd_turn__update_plan", input: ["advance": true]))
        XCTAssertEqual(board.tasks[0].progress?.done, 1)
        XCTAssertEqual(board.tasks[0].activeStep, "Build")
        board.apply(event("PostToolUse", at: 3, tool: "mcp__ccd_turn__update_plan", input: ["done": [2], "start": 3]))
        XCTAssertEqual(board.tasks[0].progress?.done, 2)
        XCTAssertEqual(board.tasks[0].activeStep, "Test")

        board.apply(event("PostToolUse", at: 4, tool: "mcp__ccd_turn__wrap_up", input: ["recap": "Done.", "ask": "Commit this?"]))
        board.apply(event("Stop", at: 5))
        XCTAssertEqual(board.tasks[0].progress?.done, 3)
        XCTAssertEqual(board.tasks[0].status, .finished)
        XCTAssertEqual(board.tasks[0].detail, "Asks: Commit this?")

        // A blocking question is "needs you", not "finished".
        board.apply(event("UserPromptSubmit", at: 10, prompt: "y"))
        XCTAssertNil(board.tasks[0].progress, "a finished list clears when the next prompt starts")
        board.apply(event("PostToolUse", at: 11, tool: "mcp__ccd_turn__wrap_up", input: ["recap": "r", "ask": "Which one?", "blocked": true]))
        XCTAssertEqual(board.apply(event("Stop", at: 12)), .needsInput(board.tasks[0].id))
        XCTAssertEqual(board.tasks[0].detail, "Which one?")
    }

    func testTaskCreateAndUpdate() {
        var board = Board()
        board.apply(event("UserPromptSubmit", prompt: "x"))
        board.apply(event("PostToolUse", at: 1, tool: "TaskCreate", input: ["subject": "First"], response: ["task": ["id": "1", "subject": "First"]]))
        board.apply(event("PostToolUse", at: 2, tool: "TaskCreate", input: ["subject": "Second"], response: "Task #2 created successfully: Second"))
        board.apply(event("PostToolUse", at: 3, tool: "TaskUpdate", input: ["taskId": "1", "status": "completed"]))
        board.apply(event("PostToolUse", at: 4, tool: "TaskUpdate", input: ["taskId": "2", "status": "in_progress"]))
        XCTAssertEqual(board.tasks[0].progress?.done, 1)
        XCTAssertEqual(board.tasks[0].progress?.total, 2)
        XCTAssertEqual(board.tasks[0].activeStep, "Second")
    }

    func testSessionEndPausesWorkInFlightOnly() {
        var board = Board()
        board.apply(event("UserPromptSubmit", "a", prompt: "x"))
        board.apply(event("UserPromptSubmit", "b", prompt: "y"))
        board.apply(event("Stop", "b", at: 1))
        board.apply(event("SessionEnd", "a", at: 2))
        board.apply(event("SessionEnd", "b", at: 2))
        XCTAssertEqual(board.tasks[0].status, .paused)
        XCTAssertEqual(board.tasks[1].status, .finished)
    }

    func testTitleCleaning() {
        XCTAssertEqual(Board.title(from: ""), "Claude session")
        XCTAssertEqual(Board.title(from: "<pasted>\n\n  hello   world "), "Hello world")
        XCTAssertEqual(Board.title(from: String(repeating: "word ", count: 40)).count, 80)
    }

    func testTranscriptInterruptDetection() {
        let interrupted = """
        {"type":"assistant","message":{"content":"working"}}
        {"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}
        {"type":"file-history-snapshot"}
        """
        XCTAssertTrue(TranscriptProbe.wasInterrupted(tail: interrupted))
        let resumed = interrupted + "\n{\"type\":\"user\",\"message\":{\"content\":\"carry on\"}}"
        XCTAssertFalse(TranscriptProbe.wasInterrupted(tail: resumed))
    }

    func testEventParsingFromHookJSON() throws {
        let json = #"{"session_id":"abc","hook_event_name":"PermissionRequest","cwd":"/tmp/x","tool_name":"Bash","tool_input":{"command":"ls"},"agent_id":"sub1"}"#
        let event = try XCTUnwrap(HookEvent(data: Data(json.utf8), date: t0))
        XCTAssertEqual(event.name, "PermissionRequest")
        XCTAssertEqual(event.toolInput?["command"] as? String, "ls")
        XCTAssertEqual(event.agentID, "sub1")
        XCTAssertNil(HookEvent(data: Data("not json".utf8), date: t0))
    }
}

final class HookInstallerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tether-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func read(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testInstallKeepsExistingSettingsAndUninstallRestoresThem() throws {
        let settings = dir.appendingPathComponent("settings.json")
        let original: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["matcher": "", "hooks": [["type": "command", "command": "say done"]]]]],
        ]
        try JSONSerialization.data(withJSONObject: original).write(to: settings)
        let installer = HookInstaller(paths: TetherPaths(home: dir.appendingPathComponent("home with space")), settingsURL: settings)

        XCTAssertFalse(installer.isInstalled())
        try installer.install()
        try installer.install()  // twice must not duplicate
        XCTAssertTrue(installer.isInstalled())

        var now = try read(settings)
        XCTAssertEqual(now["model"] as? String, "opus")
        let hooks = try XCTUnwrap(now["hooks"] as? [String: Any])
        XCTAssertEqual((hooks["Stop"] as? [Any])?.count, 2)
        XCTAssertEqual((hooks["UserPromptSubmit"] as? [Any])?.count, 1)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installer.paths.hookScript.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installer.paths.backups.path).count, 1)

        try installer.uninstall()
        XCTAssertFalse(installer.isInstalled())
        now = try read(settings)
        XCTAssertEqual(now as NSDictionary, original as NSDictionary)
    }

    func testInvalidSettingsAreLeftUntouched() throws {
        let settings = dir.appendingPathComponent("settings.json")
        try "{ not json".write(to: settings, atomically: true, encoding: .utf8)
        let installer = HookInstaller(paths: TetherPaths(home: dir.appendingPathComponent("home")), settingsURL: settings)
        XCTAssertThrowsError(try installer.install())
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "{ not json")
    }

    func testHookScriptSpoolsEventsInOrder() throws {
        let paths = TetherPaths(home: dir.appendingPathComponent("home with space"))
        let installer = HookInstaller(paths: paths)
        try installer.writeScript()

        for name in ["UserPromptSubmit", "PreToolUse", "Stop"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", installer.command]
            let stdin = Pipe(), stdout = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            try process.run()
            stdin.fileHandleForWriting.write(Data(#"{"session_id":"s","hook_event_name":"\#(name)","prompt":"hello"}"#.utf8))
            try stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            // Anything printed would be injected into the Claude session.
            XCTAssertTrue(stdout.fileHandleForReading.readDataToEndOfFile().isEmpty)
        }

        XCTAssertEqual(EventSpool.drain(paths).map(\.name), ["UserPromptSubmit", "PreToolUse", "Stop"])
        XCTAssertTrue(EventSpool.drain(paths).isEmpty)
    }
}

final class SessionOriginTests: XCTestCase {
    func testHookHeaderIsParsedAndMergedIntoTheTask() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tether-origin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = TetherPaths(home: dir)
        let installer = HookInstaller(paths: paths)
        try installer.writeScript()

        func fire(_ json: String, env: [String: String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", installer.command]
            process.environment = env
            let stdin = Pipe()
            process.standardInput = stdin
            try process.run()
            stdin.fileHandleForWriting.write(Data(json.utf8))
            try stdin.fileHandleForWriting.close()
            process.waitUntilExit()
        }

        try fire(#"{"session_id":"s","hook_event_name":"UserPromptSubmit","prompt":"hello"}"#, env: [
            "CLAUDE_CODE_ENTRYPOINT": "claude-desktop",
            "CLAUDE_CODE_HOST_SESSION_ID": "local_abc-123",
            "__CFBundleIdentifier": "com.anthropic.claudefordesktop",
        ])
        // A later event without the app's variables must not wipe what is known.
        try fire(#"{"session_id":"s","hook_event_name":"Stop"}"#, env: [:])

        let events = EventSpool.drain(paths)
        XCTAssertEqual(events.map(\.name), ["UserPromptSubmit", "Stop"])
        XCTAssertEqual(events[0].origin.hostSessionID, "local_abc-123")
        XCTAssertNotNil(events[0].origin.claudePID)

        var board = Board()
        events.forEach { board.apply($0) }
        XCTAssertEqual(board.tasks[0].origin?.entrypoint, "claude-desktop")
        XCTAssertEqual(board.tasks[0].origin?.hostSessionID, "local_abc-123")
        XCTAssertEqual(board.tasks[0].origin?.bundleID, "com.anthropic.claudefordesktop")
        XCTAssertEqual(board.tasks[0].status, .finished)
    }

    func testBoardsSavedBeforeOriginExistedStillLoad() throws {
        var board = Board()
        board.tasks.append(TaskItem(title: "Old"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(board)) as? [String: Any])
        var tasks = try XCTUnwrap(object["tasks"] as? [[String: Any]])
        tasks[0].removeValue(forKey: "origin")
        object["tasks"] = tasks
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = try decoder.decode(Board.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(loaded.tasks[0].title, "Old")
    }
}

final class HardeningTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tether-hardening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func fire(_ installer: HookInstaller, _ json: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", installer.command]
        let stdin = Pipe()
        process.standardInput = stdin
        try process.run()
        stdin.fileHandleForWriting.write(Data(json.utf8))
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    func testOutOfRangeStepNumbersFromTheModelAreIgnored() {
        var board = Board()
        board.apply(HookEvent(name: "UserPromptSubmit", sessionID: "s", prompt: "x"))
        let plan = "mcp__ccd_turn__update_plan"
        board.apply(HookEvent(name: "PostToolUse", sessionID: "s", toolName: plan,
                              toolInput: ["items": [["content": "A", "status": "pending"]]]))
        for bad: Any in [1e30, -1e30, 0, -1, Int.min, Int.max, 2.5, "nope", Double.nan, Double.infinity] {
            board.apply(HookEvent(name: "PostToolUse", sessionID: "s", toolName: plan, toolInput: ["start": bad, "done": [bad]]))
        }
        XCTAssertEqual(board.tasks[0].steps.map(\.state), [.pending])
        board.apply(HookEvent(name: "PostToolUse", sessionID: "s", toolName: plan, toolInput: ["done": [1.0]]))
        XCTAssertEqual(board.tasks[0].steps.map(\.state), [.done])
    }

    func testEverythingTetherWritesIsOwnerOnly() throws {
        let paths = TetherPaths(home: dir.appendingPathComponent("home"))
        // A folder left world-readable by an earlier version gets tightened.
        try FileManager.default.createDirectory(at: paths.events, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let installer = HookInstaller(paths: paths, settingsURL: dir.appendingPathComponent("settings.json"))
        try #"{"model":"opus"}"#.write(to: installer.settingsURL, atomically: true, encoding: .utf8)
        try installer.install()
        try fire(installer, #"{"session_id":"s","hook_event_name":"UserPromptSubmit","prompt":"secret plan"}"#)
        BoardFile.save(Board(), paths)

        XCTAssertEqual(try mode(paths.home), 0o700)
        XCTAssertEqual(try mode(paths.events), 0o700)
        XCTAssertEqual(try mode(paths.backups), 0o700)
        XCTAssertEqual(try mode(paths.board), 0o600)
        let event = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: paths.events.path).first)
        XCTAssertEqual(try mode(paths.events.appendingPathComponent(event)), 0o600)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: paths.backups.path).first)
        XCTAssertEqual(try mode(paths.backups.appendingPathComponent(backup)), 0o600)
    }

    func testSpoolFileWithAbsurdTimestampIsReadAsNow() throws {
        let paths = TetherPaths(home: dir.appendingPathComponent("home"))
        try paths.ensure()
        try Data(#"{"session_id":"s","hook_event_name":"Stop"}"#.utf8)
            .write(to: paths.events.appendingPathComponent("1e300-1.json"))
        let events = EventSpool.drain(paths)
        XCTAssertEqual(events.count, 1)
        XCTAssertLessThan(abs(events[0].date.timeIntervalSinceNow), 60)
    }

    func testSymlinkedSettingsStayASymlink() throws {
        let real = dir.appendingPathComponent("dotfiles-settings.json")
        try #"{"model":"opus"}"#.write(to: real, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let installer = HookInstaller(paths: TetherPaths(home: dir.appendingPathComponent("home")), settingsURL: link)
        try installer.install()

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertTrue(try String(contentsOf: real, encoding: .utf8).contains("hook.sh"))
        XCTAssertTrue(installer.isInstalled())
    }

    func testUninstallRemovesOnlyTethersCommandFromASharedGroup() throws {
        let settings = dir.appendingPathComponent("settings.json")
        let installer = HookInstaller(paths: TetherPaths(home: dir.appendingPathComponent("home")), settingsURL: settings)
        let shared: [String: Any] = ["hooks": ["Stop": [["matcher": "", "hooks": [
            ["type": "command", "command": "say done"],
            ["type": "command", "command": installer.command],
        ]]]]]
        try JSONSerialization.data(withJSONObject: shared).write(to: settings)
        try installer.uninstall()

        let now = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
        let stop = try XCTUnwrap((now["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])
        XCTAssertEqual(stop.count, 1)
        XCTAssertEqual((stop[0]["hooks"] as? [[String: Any]])?.compactMap { $0["command"] as? String }, ["say done"])
    }

    func testUnexpectedHooksShapeIsLeftUntouched() throws {
        let settings = dir.appendingPathComponent("settings.json")
        let original = #"{"hooks":{"Stop":"not a list"}}"#
        try original.write(to: settings, atomically: true, encoding: .utf8)
        let installer = HookInstaller(paths: TetherPaths(home: dir.appendingPathComponent("home")), settingsURL: settings)
        XCTAssertThrowsError(try installer.install())
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), original)
    }

    func testOldBackupsArePruned() throws {
        let settings = dir.appendingPathComponent("settings.json")
        try #"{"model":"opus"}"#.write(to: settings, atomically: true, encoding: .utf8)
        let installer = HookInstaller(paths: TetherPaths(home: dir.appendingPathComponent("home")), settingsURL: settings)
        for _ in 0..<(HookInstaller.backupsKept + 3) {
            try installer.install()
            try installer.uninstall()
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: installer.paths.backups.path)
        XCTAssertEqual(backups.count, HookInstaller.backupsKept)
    }

    func testTranscriptProbeOnlyOpensRegularJSONLFiles() throws {
        let marker = #"{"type":"user","message":{"content":"[Request interrupted by user]"}}"#
        let good = dir.appendingPathComponent("t.jsonl")
        try marker.write(to: good, atomically: true, encoding: .utf8)
        XCTAssertTrue(TranscriptProbe.wasInterrupted(transcriptPath: good.path))

        let wrongName = dir.appendingPathComponent("t.txt")
        try marker.write(to: wrongName, atomically: true, encoding: .utf8)
        XCTAssertFalse(TranscriptProbe.wasInterrupted(transcriptPath: wrongName.path))

        // A named pipe would block a reader forever; it must be refused, not opened.
        let pipe = dir.appendingPathComponent("pipe.jsonl")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        XCTAssertFalse(TranscriptProbe.wasInterrupted(transcriptPath: pipe.path))
    }
}
