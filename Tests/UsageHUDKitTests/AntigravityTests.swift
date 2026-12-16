import Foundation
import XCTest
@testable import UsageHUDKit

final class AntigravityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_820_000)

    func testNormalizesRemainingQuotaAndInactiveResets() throws {
        let payload: [String: Any] = [
            "plan_tier": "Google AI Ultra",
            "quota": [
                "3p-weekly": ["remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z", "reset_in_seconds": 0],
                "gemini-weekly": ["remaining_fraction": 0, "reset_time": "2026-12-03T21:10:05Z"],
                "gemini-5h": ["remaining_fraction": 0.8518641, "reset_in_seconds": 240],
                "3p-5h": ["remaining_fraction": 1],
                "disabled": ["remaining_fraction": 0, "disabled": true],
                "credits": ["remaining_amount": 20],
                "invalid": ["remaining_fraction": false],
                "unavailable": NSNull()
            ] as [String: Any]
        ]
        let reading = try XCTUnwrap(AntigravityUsage.reading(from: payload, at: now))
        XCTAssertEqual(reading.meterWindows.map(\.id), ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
        XCTAssertEqual(reading.plan, "Google AI Ultra")
        XCTAssertEqual(try XCTUnwrap(reading.windows[0].percentUsed), 14.81359, accuracy: 0.00001)
        XCTAssertEqual(reading.windows[0].resetsAt, now.addingTimeInterval(240))
        XCTAssertEqual(reading.windows[1].percentUsed, 100)
        XCTAssertEqual(reading.windows[1].resetsAt, ISO8601DateFormatter().date(from: "2026-12-03T21:10:05Z"))
        XCTAssertNil(reading.windows[3].resetsAt)
        XCTAssertEqual(reading.windows[3].currentPercent(at: now), 0)
        XCTAssertNil(AntigravityUsage.reading(from: ["quota": NSNull()], at: now))
        XCTAssertNil(AntigravityUsage.reading(from: ["quota": ["x": ["remaining_amount": 20]]], at: now))
    }

    /// A fake TUI runs the configured callback through sh, as agy does, first without quotas.
    /// Exercise the terminal, framing, cleanup and inherited account isolation without a sign-in.
    func testCLIWaitsForQuotaAndRemovesThePrivateProfile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let executable = dir.appendingPathComponent("fake agy")
        let script = #"""
        #!/bin/sh
        set -eu
        test -t 0 && test -t 1 && test -z "${GEMINI_API_KEY:-}" || exit 1
        test "$1" = --gemini_dir && test "$3" = --app_data_dir && test "$5" = --settings || exit 2
        dirname "$2" > "$TEST_ROOT"
        command=$(printf '%s' "$6" | /usr/bin/plutil -extract statusLine.command raw -o - -)
        printf '%s' '{"quota":null}' | /bin/sh -c "$command"
        printf '%s' '{"quota":{"gemini-5h":{"remaining_fraction":0.75}}}' | /bin/sh -c "$command"
        exec /bin/sleep 30
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let record = dir.appendingPathComponent("root")
        let env = ["USAGEHUD_AGY_BIN": executable.path, "GEMINI_API_KEY": "fixture", "TEST_ROOT": record.path]
        let reading = try AntigravityCLI.read(environment: env, timeout: 3).get()
        XCTAssertEqual(reading.windows.first?.percentUsed, 25)
        let profile = try String(contentsOf: record, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile))
    }

    func testTimeoutTerminatesAStalledCLI() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("stalled-agy")
        let pidFile = dir.appendingPathComponent("pid")
        let script = #"""
        #!/bin/sh
        trap '' TERM
        printf '%s' "$$" > "$PID_FILE"
        exec /bin/sleep 30
        """#
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let result = AntigravityCLI.read(environment: ["USAGEHUD_AGY_BIN": fake.path, "PID_FILE": pidFile.path], timeout: 1)
        XCTAssertEqual(result, .failure(.quotaUnavailable))
        let pid = try XCTUnwrap(Int32(try String(contentsOf: pidFile, encoding: .utf8)))
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testMissingCLI() {
        XCTAssertEqual(AntigravityCLI.read(environment: ["USAGEHUD_AGY_BIN": "/missing/antigravity"]), .failure(.cliMissing))
    }
}
