import Foundation
import LoomCompiler
@_spi(LoomTools) import LoomUI
import LoomCore

public protocol LoomAgentHost: LoomEditingHost {
    var themes: [(name: String, theme: LoomTheme)] { get }
    var renderDirectory: URL { get }
    func versionReport() -> [String: Any]?
    func pendingChanges() -> [[String: Any]]
    func markChangeFailed(id: String, reason: String) throws
    func retryChange(id: String) throws
    func demo(source: String, title: String, id: String?)
}

extension LoomAgentHost {
    public func versionReport() -> [String: Any]? { nil }
    public func pendingChanges() -> [[String: Any]] { [] }
    public func markChangeFailed(id: String, reason: String) throws { throw LoomToolError("this host does not keep change records") }
    public func retryChange(id: String) throws { throw LoomToolError("this host does not keep change records") }
}

public final class LoomAgentTools: LoomEditingTools {
    public let host: LoomAgentHost

    public var previewSkins: (() -> [String: () throws -> LoomPreviewSkin])?
    public var previewContracts = LoomHostProfile.current.previewContracts
    public var recordingView: ((String) throws -> LoomView?)?
    var recordings: [String: LoomRecording] = [:]

    public init(host: LoomAgentHost, contracts: Set<String> = LoomHostProfile.current.contractNames) {
        self.host = host
        super.init(editing: host, contracts: contracts)
    }

    public override class var specs: [LoomToolSpec] { screenSpecs + [
        LoomToolSpec(name: "loom_diff", description: "Compare screen history versions.", parameters: [("id", "string", "screen id"), ("version", "number", "baseline"), ("to", "number", "target"), ("points", "number", "geometry tolerance"), ("color", "number", "channel tolerance")], required: ["id", "version"]),
        LoomToolSpec(name: "loom_record_start", description: "Start a bounded, local recording.", parameters: [("screen", "string", "screen id"), ("seconds", "number", "1 through 60")], required: ["screen"]),
        LoomToolSpec(name: "loom_record_stop", description: "Stop local capture.", parameters: [("screen", "string", "screen id")], required: ["screen"]),
        LoomToolSpec(name: "loom_replay", description: "Rebuild a recorded frame in the VM.", parameters: [("screen", "string", "screen id"), ("step", "number", "frame index")], required: ["screen"]),
        LoomToolSpec(name: "loom_step", description: "Step forward or back.", parameters: [("screen", "string", "screen id"), ("direction", "string", "forward or back")], required: ["screen"]),
        LoomToolSpec(name: "loom_task", description: "Fix measured layout findings with bounded AST edits.", parameters: [("goal", "string", "layout rule"), ("screen", "string", "screen id"), ("budget", "number", "max attempts"), ("tokens", "number", "max estimated tokens"), ("variants", "array", "candidate edits")], required: ["goal", "screen", "budget"]),
        LoomToolSpec(name: "loom_ast", description: "Apply compiler edits after preview checks.", parameters: [("id", "string", "screen id"), ("edits", "array", "structural operations")], required: ["id", "edits"]),
        LoomToolSpec(name: "loom_contract_test", description: "Render a contract sample and inspect its invariants.", parameters: [("component", "string", "contract name"), ("skin", "string", "skin id")], required: ["component"]),
        LoomToolSpec(name: "loom_previews", description: "Compare screen or component variants in a labeled sheet.", parameters: [("screen", "string", "screen id"), ("component", "string", "contract name"), ("variants", "array", "sizes, skins, themes and edits")], required: ["variants"]),
    ] + LoomReadingTools.graphSpecs + [
        LoomToolSpec(name: "loom_budget", description: "Measure mock interactions against the screen budget.", parameters: [("screen", "string", "screen id")], required: ["screen"]),
        LoomToolSpec(name: "loom_query", description: "Find matching elements in a screen.", parameters: [("screen", "string", "screen id"), ("selector", "string", "kind=text and truncated")], required: ["screen", "selector"]),
        LoomToolSpec(name: "loom_tree", description: "Inspect a screen subtree.", parameters: [("screen", "string", "screen id"), ("element", "string", "id or @ path"), ("tokens", "number", "reply budget")], required: ["screen"]),
        LoomToolSpec(name: "loom_why", description: "Explain position, truncation or color.", parameters: [("screen", "string", "screen id"), ("element", "string", "id or @ path"), ("question", "string", "why")], required: ["screen", "element", "question"]),
        LoomToolSpec(name: "loom_render", description: "Renders Loom source or a screen to a PNG and returns its path, the element tree, emitted events and timings. With id and edits, renders the screen with the edits applied. Actions run in order: {\"tap\": \"text or id\"}, {\"set\": {\"slot\": value}}, {\"scroll\": dy}. App actions are recorded in skippedActions, not run.", parameters: [("source", "string", "Loom source"), ("id", "string", "screen id (instead of source)"), ("edits", "array", editsDescription), ("state", "object", "initial state slot values"), ("width", "number", "default 400"), ("height", "number", "default 700"), ("theme", "string", "theme name, e.g. Day or Night"), ("actions", "array", "interactions to run before capturing")], required: []),
    ] + screenEditingSpecs + [
        LoomToolSpec(name: "loom_version", description: "Reports the host's flavour, build, Loom revision and ABI, and every screen change with the base it was made against and its state: current, reapplied (merged onto a newer screen), pending (waiting to be redone) or failed.", parameters: [], required: []),
        LoomToolSpec(name: "loom_pending_changes", description: "Lists changes that could not follow a newer bundled screen, with the user's request, the old diff and the reason. Redo one with loom_read_screen (now the new screen) and loom_write_screen; mark it failed if it can't be redone, or retry a failed one.", parameters: [("failed", "string", "screen id whose redo failed"), ("reason", "string", "why it failed"), ("retry", "string", "screen id of a failed change to queue again")], required: []),
    ] + componentEditingSpecs + [
        LoomToolSpec(name: "loom_demo", description: "Opens the Loom editor with a live preview so the user can see and try the source.", parameters: [("source", "string", "Loom source"), ("id", "string", "screen id (instead of source, or to save into)"), ("title", "string", "window title")], required: []),
    ] }

    override func reviewChange(id: String, original: String, source: String, into report: inout [String: Any]) -> Bool {
        do {
            var review = try transaction(id, original, source)
            if var previews = review["previews"] as? [[String: Any]], !previews.isEmpty {
                report["changes"] = previews[0].removeValue(forKey: "changes")
                review["previews"] = previews
            }
            report["transaction"] = review
            return review["passed"] as? Bool == true
        } catch {
            report["transaction"] = ["passed": false, "failures": [String(describing: error)]] as [String: Any]
            return false
        }
    }

    override func dispatch(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
        switch name {
        case "loom_contract_test": return try contractTest(args)
        case "loom_previews": return try previews(args)
        case "loom_record_start", "loom_record_stop", "loom_replay", "loom_step":
            return try trace(name, id: screenId(["id": string(args, "screen")]), args: args)
        case "loom_budget":
            let id = try screenId(["id": string(args, "screen")])
            guard let source = host.source(of: id) else { throw LoomToolError("Screen unavailable") }
            let file = (host as? LoomDirectoryHost)?.screenURL(id)
            let scenario = try file.map { try LoomScenarioFile.load(beside: $0).resolve(nil) } ?? LoomScenario()
            let document = try compile(source, id: id, useCurrentSource: true)
            return try LoomDeveloperTools(trust: host.overrideTrust).measureBudget(document, file: file, scenario: scenario, registry: host.overrideLibraries, trust: host.overrideTrust)
        case "loom_diff":
            let id = try screenId(args)
            let before = try historical(id, args, "version")
            let after = try args["to"] == nil ? host.source(of: id) : historical(id, args, "to")
            guard let after else { throw LoomToolError("No current source") }
            return ["changes": try visualDiff(id, before, after, args)]
        case "loom_tree", "loom_why", "loom_query":
            var preview = args
            preview["id"] = try string(args, "screen")
            if name == "loom_query" { _ = try string(args, "selector") }
            if name == "loom_why" {
                _ = try string(args, "element")
                _ = try string(args, "question")
            }
            return try render(preview, inspect: true)
        case "loom_render":
            return try render(args)
        case "loom_task":
            let id = try screenId(["id": string(args, "screen")])
            return try task(id, goal: string(args, "goal"), attempts: count(args, "budget") ?? 0, tokens: count(args, "tokens") ?? 4000, args: args)
        case "loom_ast":
            guard let edits = args["edits"] as? [[String: String]], edits.allSatisfy({ $0["op"] != nil }) else { throw LoomToolError("Expected structural operations") }
            return try dispatch("loom_edit_screen", args)
        case "loom_version":
            return host.versionReport() ?? ["tracked": false]
        case "loom_pending_changes":
            if let id = args["failed"] as? String, !id.isEmpty {
                try host.markChangeFailed(id: id, reason: (args["reason"] as? String) ?? "")
            }
            if let id = args["retry"] as? String, !id.isEmpty {
                try host.retryChange(id: id)
            }
            return ["changes": host.pendingChanges()]
        case "loom_demo":
            let id = try args["id"] == nil ? nil : screenId(args)
            guard let source = (args["source"] as? String) ?? id.flatMap({ host.source(of: $0) }) else { throw LoomToolError("pass source or id") }
            host.demo(source: source, title: (args["title"] as? String) ?? id ?? "Loom demo", id: id)
            return ["shown": true]
        default:
            return try super.dispatch(name, args)
        }
    }

    private func visualDiff(_ id: String, _ before: String, _ after: String, _ args: [String: Any]) throws -> [[String: Any]] {
        func rows(_ source: String) throws -> [[String: Any]] {
            let preview = try render(["id": id, "source": source, "tokens": 64000, "width": args["width"] ?? 400], inspect: true)
            guard let rows = preview["elements"] as? [[String: Any]] else { throw LoomToolError("Cannot preview " + id) }
            return rows
        }
        return try LoomElementDiff.compare(rows(before), rows(after), points: tolerance(args, "points") ?? 0, color: count(args, "color") ?? 0)
    }

    private func tolerance(_ args: [String: Any], _ key: String) throws -> Double? {
        guard let value = args[key] else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue >= 0, number.doubleValue <= 1_000_000 else { throw LoomToolError("\(key) must be a non-negative number") }
        return number.doubleValue
    }

    private func render(_ args: [String: Any], inspect: Bool = false) throws -> [String: Any] {
        let id = try args["id"] == nil ? nil : screenId(args)
        let supplied: String?
        if let id, args["edits"] != nil {
            supplied = try patched(id: id, args["edits"])
        } else {
            supplied = args["source"] as? String
        }
        guard let source = supplied ?? id.flatMap({ host.source(of: $0) }) else { throw LoomToolError("pass source or id") }
        let doc: Document
        do {
            doc = try compile(source, id: id, useCurrentSource: supplied == nil)
        } catch let e as LoomCompilation.Failure {
            return compileErrors(e)
        }
        if let id { doc.symbols?.assignRootFile(id + ".loom") }
        var context = host.context
        if let name = args["theme"] as? String {
            guard let theme = host.themes.first(where: { $0.name.lowercased() == name.lowercased() })?.theme else { throw LoomToolError("unknown theme \(name); themes: \(host.themes.map { $0.name }.joined(separator: ", "))") }
            context.theme = theme
        }
        context.nativeControls = []
        var skippedActions: [String] = []
        context.libraries = context.libraries.recordingActions(keeping: .standard) { name in
            if !skippedActions.contains(name) { skippedActions.append(name) }
        }
        func dimension(_ key: String, _ fallback: Double) -> CGFloat {
            let v = (args[key] as? NSNumber)?.doubleValue ?? fallback
            return CGFloat(v.isFinite ? max(1, min(4096, v.rounded())) : fallback)
        }
        let size = CGSize(width: dimension("width", 400), height: dimension("height", 700))
        let state = ((args["state"] as? [String: Any]) ?? [:]).mapValues { Value(json: $0) }
        let t0 = ProcessInfo.processInfo.systemUptime
        let view = LoomView(document: doc, context: context, initialState: state, frame: CGRect(origin: .zero, size: size), startsSources: false)
        view.trust = .user
        var events: [[String: Any]] = []
        view.onEmit = { [unowned view] name, values in
            let redactor = view.runtime.redactor()
            events.append(["event": name, "args": values.map { redactor.value($0).json }])
        }
        view.updateNow()
        let firstMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        var notes: [String] = []
        for action in (args["actions"] as? [[String: Any]]) ?? [] {
            if let target = action["tap"] as? String {
                guard let e = view.findTappable(target) else {
                    notes.append("nothing tappable matches \"\(target)\"")
                    continue
                }
                view.tap(e)
            } else if let values = action["set"] as? [String: Any] {
                for (k, v) in values { view.runtime.set(k, Value(json: v)) }
            } else if let dy = (action["scroll"] as? NSNumber)?.doubleValue, let scroll = view.firstScroll() {
                view.scroll(scroll, by: CGFloat(dy))
            }
            view.updateNow()
        }
        if !skippedActions.isEmpty { notes.append("previews don't run app actions; skipped: \(skippedActions.joined(separator: ", "))") }
        if inspect {
            if let selector = args["selector"] as? String {
                return try LoomElementIndex(view.inspectionRows()).query(selector, tokens: args["tokens"] as? Int ?? 2000)
            }
            let element = args["element"] as? String
            let rows = view.agentTree(limit: 5000, details: true, element: element, question: args["question"] as? String, tokens: args["tokens"] as? Int ?? 8000)
            if let element, rows.isEmpty { throw LoomToolError("No element \(element) within the budget") }
            return ["elements": rows]
        }
        let url = host.renderDirectory.appendingPathComponent("loom-\(UUID().uuidString.prefix(8)).png")
        try? FileManager.default.createDirectory(at: host.renderDirectory, withIntermediateDirectories: true)
        guard let png = view.snapshotPNG(scale: 2) else { throw LoomToolError("render failed") }
        try png.write(to: url)
        let redactor = view.runtime.redactor()
        var finalState: [String: Any] = [:]
        for slot in doc.state { finalState[slot.name] = view.runtime.value(of: slot.name).map { redactor.slot(slot.name, $0).json } ?? NSNull() }
        var out: [String: Any] = ["png": url.path, "width": size.width, "height": size.height, "renderMs": round(firstMs * 10) / 10, "layers": view.metrics.liveLayers, "events": events, "state": finalState, "tree": view.agentTree(limit: 400)]
        if !notes.isEmpty { out["notes"] = notes }
        if !skippedActions.isEmpty { out["skippedActions"] = skippedActions }
        return out
    }
}
