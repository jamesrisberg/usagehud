import Darwin
import Foundation

/// Starts a prompt-free CLI in a private workspace. Its status-line callback writes framed JSON
/// into a FIFO. The terminal output is discarded and only normalized quota leaves this reader.
struct AntigravityCLI {
    private static let launch = #"""
    trap '/bin/rm -rf "$1"' EXIT
    bin="${USAGEHUD_AGY_BIN:-}"
    if [ -z "$bin" ]; then bin=$(command -v agy); fi
    [ -n "$bin" ] && [ -x "$bin" ] || exit 127
    "$bin" --gemini_dir "$1/profile" --app_data_dir quota --settings "$2" <&1 &
    cli=$!
    # stdin is a pipe owned by the HUD. EOF also arrives if the app quits mid-read.
    exec 3<&0
    (
        IFS= read -r line <&3
        kill -TERM "$cli" 2>/dev/null || exit 0
        /bin/sleep 0.5
        kill -KILL "$cli" 2>/dev/null
    ) &
    watcher=$!
    wait "$cli"
    status=$?
    kill "$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    exit "$status"
    """#

    static func read(environment: [String: String] = ProcessInfo.processInfo.environment,
                     timeout: TimeInterval = 15) -> Result<UsageReading, FetchProblem> {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("usagehud-agy-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let fifo = root.appendingPathComponent("status.fifo")
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return .failure(.quotaUnavailable) }
        defer { try? files.removeItem(at: root) }
        do {
            try files.createDirectory(at: workspace, withIntermediateDirectories: false)
        } catch { return .failure(.quotaUnavailable) }

        guard mkfifo(fifo.path, 0o600) == 0 else { return .failure(.quotaUnavailable) }
        let input = open(fifo.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { return .failure(.quotaUnavailable) }
        defer { close(input) }

        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { return .failure(.quotaUnavailable) }
        defer { close(master) }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        let lifetime = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.currentDirectoryURL = workspace
        let callback = #"{ /bin/cat; printf '\0'; } > "$USAGEHUD_QUOTA_FIFO""#
        let settings = ["statusLine": ["type": "command", "command": callback]]
        guard let json = try? JSONEncoder().encode(settings) else { return .failure(.quotaUnavailable) }
        process.arguments = ["-c", launch, "usagehud-antigravity", root.path,
                             String(decoding: json, as: UTF8.self)]
        var env = environment
        for key in ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS", "GOOGLE_CLOUD_PROJECT",
                    "GOOGLE_CLOUD_LOCATION", "GOOGLE_GENAI_USE_VERTEXAI", "GEMINI_HOME"] { env.removeValue(forKey: key) }
        env["PATH"] = [env["PATH"] ?? "/usr/bin:/bin", files.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
                       "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "1"
        env["TERM"] = "xterm-256color"
        env["USAGEHUD_QUOTA_FIFO"] = fifo.path
        process.environment = env
        process.standardInput = lifetime
        process.standardOutput = terminal
        process.standardError = terminal
        do { try process.run() } catch { return .failure(.quotaUnavailable) }
        try? terminal.close()
        defer {
            try? lifetime.fileHandleForWriting.close()
            let grace = ProcessInfo.processInfo.systemUptime + 1.5
            while process.isRunning && ProcessInfo.processInfo.systemUptime < grace { usleep(10_000) }
            if process.isRunning {
                let pid = process.processIdentifier
                kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
            }
            process.waitUntilExit()
        }

        return receive(from: input, terminal: master, process: process, timeout: timeout)
    }

    private static func receive(from input: Int32, terminal: Int32, process: Process,
                                timeout: TimeInterval) -> Result<UsageReading, FetchProblem> {
        var deadline = ProcessInfo.processInfo.systemUptime + timeout
        var firstReading: UsageReading?
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        var authenticating = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            var fds = [pollfd(fd: input, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: terminal, events: Int16(POLLIN), revents: 0)]
            _ = poll(&fds, 2, 100)
            if fds[1].revents & Int16(POLLIN) != 0 { _ = Darwin.read(terminal, &buffer, buffer.count) }
            if fds[0].revents & Int16(POLLIN) != 0 {
                let count = Darwin.read(input, &buffer, buffer.count)
                if count > 0 { pending.append(buffer, count: count) }
                while let end = pending.firstIndex(of: 0) {
                    let frame = pending[..<end]
                    pending.removeSubrange(...end)
                    guard let payload = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else { continue }
                    if let reading = AntigravityUsage.reading(from: payload, at: Date()) {
                        if reading.plan != nil { return .success(reading) }
                        // The account tier can arrive one status update after its quotas.
                        firstReading = reading
                        deadline = min(deadline, ProcessInfo.processInfo.systemUptime + 1)
                    }
                    authenticating = payload["agent_state"] as? String == "authenticating"
                }
                if pending.count > 1_048_576 { return .failure(.badPayload) }
            } else if !process.isRunning {
                if process.terminationStatus == 127 { return .failure(.cliMissing) }
                break
            }
        }
        if let firstReading { return .success(firstReading) }
        return .failure(authenticating ? .signedOut : .quotaUnavailable)
    }
}
