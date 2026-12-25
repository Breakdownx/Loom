#if os(Windows) && LOOM_PLATFORM_SERVICES
import CLoomHost
import Foundation
import PlatformServices
import PlatformWindows

final class HostShell: WindowsBrowserShell {
    private struct Recycling {
        let paths: [String]
        let completion: (Result<[String: String], Error>) -> Void
        var moved: [String] = []
    }

    private static let lock = NSLock()
    private static var lastID: UInt32 = 0
    private static var recycling: [UInt32: Recycling] = [:]
    private static var program: String?

    func openURI(_ uri: String) -> Bool { loom_workspace_visit(uri, "") }

    func openFile(_ path: String) -> Bool { !path.hasPrefix(#"\\"#) && loom_workspace_open(path) }

    func openBrowserItem(_ uri: String, progID: String) { _ = loom_workspace_visit(uri, progID) }

    func revealItems(_ paths: [String], inFolder folder: String) -> Bool { loom_workspace_reveal(folder, paths.joined(separator: "\n")) }

    func openFolder(_ folder: String) { _ = loom_workspace_reveal(folder, "") }

    func defaultProgID(forURLScheme scheme: String) -> String? {
        Self.lock.withLock {
            Self.program = nil
            loom_workspace_program(scheme) { HostShell.program = String(cString: $0) }
            return Self.program
        }
    }

    func recycle(_ paths: [String], completion: @escaping (Result<[String: String], Error>) -> Void) {
        let id = Self.lock.withLock { () -> UInt32 in
            Self.lastID &+= 1
            Self.recycling[Self.lastID] = Recycling(paths: paths, completion: completion)
            return Self.lastID
        }
        let started = loom_workspace_recycle(id, paths.joined(separator: "\n")) { HostShell.receive($0, $1, String(cString: $2)) }
        if !started { Self.receive(id, 2, "") }
    }

    private static func receive(_ id: UInt32, _ kind: UInt32, _ path: String) {
        if kind == 0 { return lock.withLock { recycling[id]?.moved.append(path) } }
        guard let done = lock.withLock({ recycling.removeValue(forKey: id) }) else { return }
        guard kind == 1 else { return done.completion(.failure(WindowsWorkspaceError.recycleFailed)) }
        done.completion(.success(Dictionary(zip(done.paths, done.moved), uniquingKeysWith: { first, _ in first })))
    }
}

final class HostSessionEvents: WindowsSessionBus {
    private static let handlersLock = NSLock()
    private static let watchLock = NSLock()
    private static var lastID = 0
    private static var handlers: [Int: (WindowsSessionSignal, @escaping () -> Void) -> Void] = [:]

    func observe(_ handler: @escaping (WindowsSessionSignal, @escaping () -> Void) -> Void) -> PlatformObservation {
        let id = Self.watchLock.withLock { () -> Int in
            let id = Self.handlersLock.withLock { () -> Int in
                Self.lastID += 1
                Self.handlers[Self.lastID] = handler
                return Self.lastID
            }
            _ = loom_workspace_observe { HostSessionEvents.receive(kind: $0, value: $1) }
            return id
        }
        return PlatformBlockObservation {
            Self.watchLock.withLock {
                let empty = Self.handlersLock.withLock { () -> Bool in
                    Self.handlers[id] = nil
                    return Self.handlers.isEmpty
                }
                if empty { loom_workspace_stop() }
            }
        }
    }

    static func signal(kind: UInt32, value: UInt32) -> WindowsSessionSignal? {
        switch kind {
        case 0: return WindowsSessionSignal.powerBroadcast(wParam: value)
        case 1: return WindowsSessionSignal.powerBroadcast(wParam: 0x8013, displayPowerState: value)
        case 2: return WindowsSessionSignal.sessionChange(wParam: value)
        default: return nil
        }
    }

    static func receive(kind: UInt32, value: UInt32) {
        guard let signal = signal(kind: kind, value: value) else { return }
        for handler in handlersLock.withLock({ Array(handlers.values) }) { handler(signal, {}) }
    }
}
#endif
