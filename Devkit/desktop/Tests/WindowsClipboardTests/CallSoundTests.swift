#if LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows
import XCTest
@testable import WindowsClipboard
#if os(Windows)
import CLoomHost
#endif

final class CallSoundTests: XCTestCase {
    private final class FakeLoopbackSource: WindowsCallSoundSource {
        private let condition = NSCondition()
        private var chunks: [[Float]] = []
        private var closed = false
        private(set) var closeCount = 0
        var onClose: (() -> Void)?

        func push(_ samples: [Float]) {
            condition.withLock {
                chunks.append(samples)
                condition.broadcast()
            }
        }

        func read() -> [Float]? {
            let deadline = Date(timeIntervalSinceNow: 0.01)
            condition.lock()
            defer { condition.unlock() }
            while chunks.isEmpty && !closed {
                if !condition.wait(until: deadline) { return closed ? nil : [] }
            }
            if !chunks.isEmpty { return chunks.removeFirst() }
            return nil
        }

        func close() {
            let callback: (() -> Void)? = condition.withLock {
                closed = true
                closeCount += 1
                condition.broadcast()
                return onClose
            }
            callback?()
        }
    }

    private final class FakeLoopbackHost: WindowsCallSoundHost {
        let build: Int
        let source = FakeLoopbackSource()

        init(build: Int = 22_631) { self.build = build }

        func open() throws -> WindowsCallSoundSource { source }
    }

    func testUnsupportedWindowsBuildThrowsUnsupported() {
        let host = FakeLoopbackHost(build: 18_362)
        let platform = WindowsPlatform(FakeOwner(), callSound: host)
        XCTAssertFalse(platform.callSound.isSupported)
        XCTAssertThrowsError(try platform.callSound.makeTap(queue: DispatchQueue(label: "callsound.unsupported"), includesMicrophone: { false }, handler: { _ in })) { error in
            XCTAssertEqual(error as? PlatformCallSoundError, .unsupported)
        }
    }

    func testSupportedWindowsBuildReportsSupported() {
        let host = FakeLoopbackHost(build: 22_631)
        let platform = WindowsPlatform(FakeOwner(), callSound: host)
        XCTAssertTrue(platform.callSound.isSupported)
    }

    #if !os(Windows)
    func testNonWindowsForwardsBaseCallSound() {
        let base = Platform.current
        let platform = WindowsPlatform(FakeOwner())
        XCTAssertTrue(platform.callSound === base.callSound)
    }
    #endif

    #if os(Windows)
    private final class FakeMicDevice {
        private let lock = NSLock()
        private var parts: [[Int16]] = []
        private var id: UInt32 = 0
        private(set) var openCount = 0
        private(set) var closeCount = 0
        let opened = LoomMicrophone(rate: 48_000, end: 0)
        var onOpen: (() -> Void)?
        var onRead: (() -> Void)?
        var onClose: (() -> Void)?

        var line: MicrophoneLine {
            MicrophoneLine(
                open: { [self] id, _ in
                    let callback: (() -> Void)? = lock.withLock {
                        self.id = id
                        openCount += 1
                        return onOpen
                    }
                    callback?()
                    return opened
                },
                read: { [self] _, samples in
                    let (result, callback): (LoomRecorded, (() -> Void)?) = lock.withLock {
                        guard !parts.isEmpty else { return (LoomRecorded(count: 0, end: 0, moved: false), nil) }
                        let part = parts.removeFirst()
                        samples.replaceSubrange(0 ..< part.count, with: part)
                        return (LoomRecorded(count: UInt32(part.count), end: 0, moved: false), onRead)
                    }
                    callback?()
                    return result
                },
                close: { [self] _ in
                    let callback: (() -> Void)? = lock.withLock {
                        closeCount += 1
                        return onClose
                    }
                    callback?()
                }
            )
        }

        func send(_ samples: [Int16]) {
            let current = lock.withLock {
                parts.append(samples)
                return id
            }
            HostMicrophone.ready(current)
        }
    }

    func testWindowsPlatformInstallsWindowsCallSound() {
        let saved = Platform.current
        defer { Platform.install(saved) }
        WindowsPlatform.install()
        XCTAssertTrue(Platform.current.callSound is WindowsCallSound)
        XCTAssertEqual(Platform.current.callSound.isSupported, WindowsCallSound().isSupported)
    }

    func testWindowsCallSoundDeliversLoopbackAndHostMicrophoneAndRespectsMute() throws {
        let loopback = FakeLoopbackHost()
        let mic = FakeMicDevice()
        let micOpened = expectation(description: "microphone opened")
        let micRead = expectation(description: "microphone sample read")
        let micClosed = expectation(description: "microphone closed on mute")
        let loopbackClosed = expectation(description: "loopback closed on stop")
        var didOpen = false
        var didRead = false
        var didCloseMic = false
        var didCloseLoopback = false
        let hookLock = NSLock()

        mic.onOpen = {
            hookLock.withLock {
                guard !didOpen else { return }
                didOpen = true
                micOpened.fulfill()
            }
        }
        mic.onRead = {
            hookLock.withLock {
                guard !didRead else { return }
                didRead = true
                micRead.fulfill()
            }
        }
        mic.onClose = {
            hookLock.withLock {
                guard !didCloseMic else { return }
                didCloseMic = true
                micClosed.fulfill()
            }
        }
        loopback.source.onClose = {
            hookLock.withLock {
                guard !didCloseLoopback else { return }
                didCloseLoopback = true
                loopbackClosed.fulfill()
            }
        }

        let micHost = HostMicrophone(line: mic.line)
        let platform = WindowsPlatform(FakeOwner(), microphone: micHost, callSound: loopback)
        let queue = DispatchQueue(label: "callsound.delivery")
        let stateLock = NSLock()
        var allowMic = true
        let bothArrived = expectation(description: "remote and local streams")
        let mutedArrived = expectation(description: "remote only when muted")
        var fulfilledBoth = false
        var fulfilledMuted = false

        let tap = try platform.callSound.makeTap(queue: queue, includesMicrophone: {
            stateLock.withLock { allowMic }
        }, handler: { streams in
            stateLock.withLock {
                if !fulfilledBoth,
                   streams.contains(where: { $0.isRemote && $0.samples.contains(where: { $0 != 0 }) }),
                   streams.contains(where: { !$0.isRemote && $0.samples.contains(where: { $0 != 0 }) }) {
                    fulfilledBoth = true
                    bothArrived.fulfill()
                } else if fulfilledBoth, !allowMic, !fulfilledMuted,
                          streams.contains(where: { $0.isRemote }),
                          !streams.contains(where: { !$0.isRemote }) {
                    fulfilledMuted = true
                    mutedArrived.fulfill()
                }
            }
        })

        try tap.start()
        XCTAssertEqual(tap.sampleRate, 48_000)

        let remoteChunk = [Float](repeating: 0.25, count: 960)
        loopback.source.push(remoteChunk)
        wait(for: [micOpened], timeout: 5)

        let micChunk = [Int16](repeating: 12_000, count: 480)
        mic.send(micChunk)
        wait(for: [micRead], timeout: 5)

        let deadline = Date(timeIntervalSinceNow: 5)
        while !stateLock.withLock({ fulfilledBoth }), Date() < deadline {
            loopback.source.push(remoteChunk)
            Thread.sleep(forTimeInterval: 0.005)
        }
        wait(for: [bothArrived], timeout: 5)

        stateLock.withLock { allowMic = false }
        loopback.source.push(remoteChunk)
        wait(for: [mutedArrived, micClosed], timeout: 5)

        tap.stop()
        wait(for: [loopbackClosed], timeout: 5)
        XCTAssertEqual(mic.openCount, 1)
        XCTAssertGreaterThanOrEqual(mic.closeCount, 1)
        XCTAssertGreaterThanOrEqual(loopback.source.closeCount, 1)
    }

    func testLiveProcessLoopbackStartsAndStopsOnWindows() throws {
        let saved = Platform.current
        defer { Platform.install(saved) }
        WindowsPlatform.install()
        try XCTSkipUnless(Platform.current.callSound.isSupported, "This Windows build has no process loopback")
        let tap = try Platform.current.callSound.makeTap(queue: DispatchQueue(label: "callsound.live"), includesMicrophone: { false }, handler: { _ in })
        try tap.start()
        Thread.sleep(forTimeInterval: 0.1)
        tap.stop()
    }
    #endif
}
#endif
