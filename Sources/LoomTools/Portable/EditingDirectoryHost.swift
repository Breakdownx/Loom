import Foundation
import LoomCompiler
import LoomCore
@_spi(LoomTools) import LoomUI

public class LoomEditingDirectoryHost: LoomReadingDirectoryHost, LoomEditingHost {
    public var historyStore: LoomOverrideHistoryStore { LoomOverrideHistoryStore(resolver: resolver) }

    public func writeDraft(id: String, source: String) -> Bool { false }

    func shownSource(of id: String) -> String {
        id == LoomOverrideHistory.componentsID ? components() : source(of: id) ?? ""
    }

    func historyChange(id: String) -> (String, String) -> Void {
        let store = historyStore
        let prior = store.prepare(id: id)
        let previous = shownSource(of: id)
        let base = id == LoomOverrideHistory.componentsID ? nil : bundledSource(of: id)
        return { source, request in
            _ = try? store.installed(prior, source: source, request: request, summary: LoomOverrideHistory.summary(from: previous, to: source), baseSource: base)
        }
    }

    public func writeScreen(id: String, source: String) throws {
        try writeScreen(id: id, source: source, request: "")
    }

    public func writeScreen(id: String, source: String, request: String) throws {
        guard LoomEditingTools.isValidScreenId(id) else { throw LoomToolError("bad screen id") }
        let change = historyChange(id: id)
        do {
            let base = bundledSource(of: id)
            if resolver.tracksVersions && base == nil { throw LoomToolError("no baseline source for \(id)") }
            try resolver.writeOverride(id: id, source: source, request: request, baseSource: base)
        } catch let e as LoomOverrideError {
            throw LoomToolError(e.description)
        }
        change(source, request)
    }

    public func revertScreen(id: String) throws {
        guard LoomEditingTools.isValidScreenId(id) else { throw LoomToolError("bad screen id") }
        if (try? moveHistory(id: id, .goto(0))) != nil { return }
        try resolver.removeOverride(id: id)
    }

    public func writeComponents(_ source: String) throws {
        do { try resolver.writeComponents(source) } catch let e as LoomOverrideError { throw LoomToolError(e.description) }
    }

    public func revertComponents() throws {
        if (try? moveHistory(id: LoomOverrideHistory.componentsID, .goto(0))) != nil { return }
        do { try resolver.removeComponents() } catch let e as LoomOverrideError { throw LoomToolError(e.description) }
    }

    public func writeComponents(_ source: String, request: String) throws {
        let change = historyChange(id: LoomOverrideHistory.componentsID)
        try writeComponents(source)
        change(source, request)
    }

    public func history(id: String) throws -> LoomOverrideHistory {
        guard LoomOverrideHistory.isValidID(id) else { throw LoomToolError("bad screen id") }
        do { return try historyStore.history(id: id) } catch let e as LoomOverrideError { throw LoomToolError(e.description) }
    }

    public func moveHistory(id: String, _ move: LoomOverrideHistory.Move) throws -> (history: LoomOverrideHistory, diff: String) {
        guard LoomOverrideHistory.isValidID(id) else { throw LoomToolError("bad screen id") }
        let isComponents = id == LoomOverrideHistory.componentsID
        if !isComponents, let problem = changeRefusal(id: id) { throw LoomToolError(problem) }
        let store = historyStore
        let before = shownSource(of: id)
        do {
            let current: LoomOverrideHistory
            do {
                current = try store.history(id: id)
            } catch let e as LoomOverrideError {
                guard move == .goto(0) else { throw e }
                try store.removeShown(id: id)
                let fresh = LoomOverrideHistory(id: id, created: store.now())
                try store.save(fresh)
                return (fresh, LoomEditingTools.shortDiff(from: before, to: shownSource(of: id), name: id))
            }
            let target = try current.target(move)
            let bundled = isComponents ? nil : bundledDocument(of: id)
            let module = !isComponents && resolver.isModule(id)
            let moved = try store.restore(id: id, to: target, baseSource: isComponents ? nil : bundledSource(of: id)) { candidate in
                if isComponents { return LoomEditingTools.componentsProblem(candidate, host: self) }
                if module { return self.resolver.validateModule(id: id, source: candidate) }
                return bundled.flatMap { self.resolver.validate(id: id, source: candidate, bundled: $0) }
            }
            return (moved, LoomEditingTools.shortDiff(from: before, to: shownSource(of: id), name: id))
        } catch let e as LoomOverrideError {
            throw LoomToolError(e.description)
        }
    }
}
