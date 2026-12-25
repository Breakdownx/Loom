#if os(Windows) && LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows
import WinSDK
import XCTest
@testable import WindowsClipboard

final class WorkspaceTests: XCTestCase {
    private var workspace: PlatformWorkspace { WindowsPlatform(FakeOwner()).workspace }

    private func file(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loom-\(UUID().uuidString)-\(name)")
        try Data(name.utf8).write(to: url)
        return url
    }

    private func recycle(_ urls: [URL]) -> (moved: [URL: URL], error: Error?) {
        var result: (moved: [URL: URL], error: Error?) = ([:], nil)
        let done = expectation(description: "recycled")
        workspace.recycle(urls) { moved, error in
            XCTAssertTrue(Thread.isMainThread)
            result = (moved, error)
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        return result
    }

    func testRecycledFilesMoveToTheRecycleBin() throws {
        let files = [try file("a #1.txt"), try file("東京.txt")]
        let result = recycle(files + files)
        XCTAssertNil(result.error)
        XCTAssertEqual(Set(result.moved.keys), Set(files))
        for (from, to) in result.moved {
            XCTAssertFalse(FileManager.default.fileExists(atPath: from.path))
            XCTAssertTrue(from.lastPathComponent.hasSuffix(try String(contentsOf: to, encoding: .utf8)))
            try FileManager.default.removeItem(at: to)
            let record = to.lastPathComponent.replacingOccurrences(of: "$R", with: "$I")
            try FileManager.default.removeItem(at: to.deletingLastPathComponent().appendingPathComponent(record))
        }
    }

    func testAFileThatIsNotThereIsAnError() throws {
        let result = recycle([URL(fileURLWithPath: #"C:\loom-missing\file.txt"#)])
        XCTAssertEqual(result.error as? WindowsWorkspaceError, .recycleFailed)
        XCTAssertTrue(result.moved.isEmpty)
    }

    func testMissingFilesAndOtherSchemesDoNotOpen() {
        XCTAssertFalse(workspace.openFile(#"C:\loom-missing\file.txt"#))
        XCTAssertFalse(workspace.open(URL(fileURLWithPath: #"C:\loom-missing\file.txt"#)))
        XCTAssertFalse(workspace.open(URL(string: "file://localhost/C$/Windows/win.ini")!))
        XCTAssertFalse(workspace.open(URL(string: "loom-unknown:value")!))
    }

    func testTheRegistryKeepsWhatIsWritten() {
        let registry = HostRegistry(), key = "Software\\Loom-" + UUID().uuidString, shell = key + "\\shell"
        let command = #""C:\Телеграм 1\App.exe" -- "%1""#, variable = Array(#"%TEMP%\a.exe"#.utf16) + [0]
        defer { XCTAssertEqual(RegDeleteTreeW(HKEY_CURRENT_USER, Array(key.utf16) + [0]), ERROR_SUCCESS) }
        XCTAssertNil(registry.string("", inUserKey: shell))
        for (name, value) in ["": command, "URL Protocol": "", "long": String(repeating: "a", count: 5_000)] {
            XCTAssertTrue(registry.setString(value, for: name, inUserKey: shell), name)
        }
        XCTAssertEqual(["", "URL Protocol", "long", "other"].map { registry.string($0, inUserKey: shell) }, [command, "", "", nil])
        XCTAssertEqual(RegSetKeyValueW(HKEY_CURRENT_USER, Array(key.utf16) + [0], nil, DWORD(REG_EXPAND_SZ), variable, DWORD(variable.count * 2)), ERROR_SUCCESS)
        XCTAssertEqual(registry.string("", inUserKey: key), #"%TEMP%\a.exe"#)
        XCTAssertFalse(registry.hasPackageIdentity)
    }

    func testTheDefaultBrowserIsOnlyKnownForWebLinks() {
        XCTAssertNotNil(workspace.urlForApplication(toOpen: URL(string: "https://telegram.org")!))
        XCTAssertNil(HostShell().defaultProgID(forURLScheme: "loom-unknown"))
    }

    func testWaitingWindowsMessagesDoNotHoldBackBlocksForTheMainThread() {
        var ran = false
        for _ in 0..<3 { XCTAssertTrue(PostThreadMessageW(GetCurrentThreadId(), UINT(WM_NULL), 0, 0)) }
        DispatchQueue.main.async { ran = true }
        WindowsPlatform.drain()
        XCTAssertTrue(ran)
    }

    func testSleepAndWakeReachTheObserversOnTheMainThread() {
        let workspace = self.workspace
        var events: [String] = []
        let woke = expectation(description: "wake")
        let sleep = workspace.observe(.willSleep) { events.append("sleep") }
        let wake = workspace.observe(.didWake) {
            XCTAssertTrue(Thread.isMainThread)
            events.append("wake")
            woke.fulfill()
        }
        HostSessionEvents.receive(kind: 0, value: 0x0004)
        HostSessionEvents.receive(kind: 0, value: 0x0007)
        wait(for: [woke], timeout: 10)
        XCTAssertEqual(events, ["sleep", "wake"])
        sleep.cancel()
        wake.cancel()
    }

    func testLockAndRemoteSessionReachTheObserversOnTheMainThread() {
        let workspace = self.workspace
        var events: [PlatformWorkspaceEvent] = []
        let done = expectation(description: "session")
        done.expectedFulfillmentCount = 8
        let observed: [PlatformWorkspaceEvent] = [
            .screenDidLock, .screenDidUnlock,
            .sessionDidResignActive, .sessionDidBecomeActive,
        ]
        let observations = observed.map { event in
            workspace.observe(event) {
                XCTAssertTrue(Thread.isMainThread)
                events.append(event)
                done.fulfill()
            }
        }
        HostSessionEvents.receive(kind: 2, value: 0x7)
        XCTAssertEqual(workspace.isScreenLocked, true)
        HostSessionEvents.receive(kind: 2, value: 0x8)
        XCTAssertEqual(workspace.isScreenLocked, false)
        HostSessionEvents.receive(kind: 2, value: 0x4)
        HostSessionEvents.receive(kind: 2, value: 0x3)
        HostSessionEvents.receive(kind: 2, value: 0x2)
        HostSessionEvents.receive(kind: 2, value: 0x1)
        wait(for: [done], timeout: 10)
        XCTAssertEqual(events, [
            .screenDidLock, .sessionDidResignActive,
            .screenDidUnlock, .sessionDidBecomeActive,
            .sessionDidResignActive, .sessionDidBecomeActive,
            .sessionDidResignActive, .sessionDidBecomeActive,
        ])
        observations.forEach { $0.cancel() }
    }

    func testDisplayPowerReachesTheObserversOnTheMainThread() {
        let workspace = self.workspace
        var events: [PlatformWorkspaceEvent] = []
        let done = expectation(description: "display")
        let sleep = workspace.observe(.screensDidSleep) {
            XCTAssertTrue(Thread.isMainThread)
            events.append(.screensDidSleep)
        }
        let wake = workspace.observe(.screensDidWake) {
            XCTAssertTrue(Thread.isMainThread)
            events.append(.screensDidWake)
        }
        HostSessionEvents.receive(kind: 1, value: 1)
        HostSessionEvents.receive(kind: 1, value: 0)
        HostSessionEvents.receive(kind: 1, value: 1)
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(Array(events.suffix(2)), [.screensDidSleep, .screensDidWake])
        sleep.cancel()
        wake.cancel()
    }

    func testSessionSignalDecodingIgnoresUnknownKindsAndValues() {
        XCTAssertEqual(HostSessionEvents.signal(kind: 0, value: 0x0004), .suspend)
        XCTAssertEqual(HostSessionEvents.signal(kind: 0, value: 0x0007), .resume)
        XCTAssertEqual(HostSessionEvents.signal(kind: 0, value: 0x0012), .resume)
        XCTAssertEqual(HostSessionEvents.signal(kind: 1, value: 0), .displayPower(on: false))
        XCTAssertEqual(HostSessionEvents.signal(kind: 1, value: 1), .displayPower(on: true))
        XCTAssertEqual(HostSessionEvents.signal(kind: 1, value: 2), .displayPower(on: true))
        XCTAssertNil(HostSessionEvents.signal(kind: 1, value: 3))
        XCTAssertEqual(HostSessionEvents.signal(kind: 2, value: 0x1), .sessionConnected(true))
        XCTAssertEqual(HostSessionEvents.signal(kind: 2, value: 0x2), .sessionConnected(false))
        XCTAssertEqual(HostSessionEvents.signal(kind: 2, value: 0x3), .sessionConnected(true))
        XCTAssertEqual(HostSessionEvents.signal(kind: 2, value: 0x4), .sessionConnected(false))
        XCTAssertEqual(HostSessionEvents.signal(kind: 2, value: 0x7), .sessionLocked(true))
        XCTAssertEqual(HostSessionEvents.signal(kind: 2, value: 0x8), .sessionLocked(false))
        XCTAssertNil(HostSessionEvents.signal(kind: 2, value: 0x5))
        XCTAssertNil(HostSessionEvents.signal(kind: 9, value: 0))
    }
}
#endif
