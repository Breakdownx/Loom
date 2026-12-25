import Foundation
import LoomCompiler
import LoomCore
@_spi(LoomTools) import LoomUI

public protocol LoomEditingHost: LoomReadingHost {
    func bundledSource(of id: String) -> String?
    func writeScreen(id: String, source: String) throws
    func writeScreen(id: String, source: String, request: String) throws
    func revertScreen(id: String) throws
    func writeComponents(_ source: String) throws
    func writeComponents(_ source: String, request: String) throws
    func revertComponents() throws
    func writeDraft(id: String, source: String) -> Bool
    func history(id: String) throws -> LoomOverrideHistory
    func moveHistory(id: String, _ move: LoomOverrideHistory.Move) throws -> (history: LoomOverrideHistory, diff: String)
}

extension LoomEditingHost {
    public func bundledSource(of id: String) -> String? { nil }
    public func writeDraft(id: String, source: String) -> Bool { false }
    public func writeScreen(id: String, source: String, request: String) throws { try writeScreen(id: id, source: source) }
    public func revertComponents() throws { throw LoomToolError("this host has no user component library to remove") }
    public func writeComponents(_ source: String, request: String) throws { try writeComponents(source) }
    public func history(id: String) throws -> LoomOverrideHistory { throw LoomToolError("this host keeps no change history") }
    public func moveHistory(id: String, _ move: LoomOverrideHistory.Move) throws -> (history: LoomOverrideHistory, diff: String) { throw LoomToolError("this host keeps no change history") }
}

public class LoomEditingTools: LoomReadingTools {
    private let editingHost: LoomEditingHost

    public init(editing host: LoomEditingHost, contracts: Set<String> = LoomHostProfile.current.contractNames) {
        self.editingHost = host
        super.init(reading: host, contracts: contracts)
    }

    public override class var specs: [LoomToolSpec] { screenSpecs + graphSpecs + screenEditingSpecs + componentEditingSpecs }

    static var screenEditingSpecs: [LoomToolSpec] {
        [
            LoomToolSpec(name: "loom_write_screen", description: "Checks and installs a screen override; the running screen updates live. Ask the user first. Pass request, the user's wish in their words, so the change can be redone when the bundled screen changes. For a small change, loom_edit_screen sends only the edits.", parameters: [("id", "string", "screen id"), ("source", "string", "Loom source"), ("request", "string", "what the user asked for, kept with the change"), ("apply", "boolean", "while the screen is open in an editor that keeps drafts, true installs the change; without it the change becomes the editor's unapplied draft")], required: ["id", "source"]),
            LoomToolSpec(name: "loom_edit_screen", description: "Changes a screen by exact text replacements on its current source (the user's change if there is one, else the original), checks the result like loom_write_screen and installs it. Every old text must occur exactly once; the edits apply in order, all or none. Returns a short diff, or compile errors with line numbers and the line's text. dry_run checks without installing. Read the screen with loom_read_screen first and copy old text from it exactly.", parameters: [("id", "string", "screen id"), ("edits", "array", editsDescription), ("request", "string", "what the user asked for, kept with the change"), ("dry_run", "boolean", "check and return the diff without installing"), ("apply", "boolean", "while the screen is open in an editor that keeps drafts, true installs the change; without it the change becomes the editor's unapplied draft")], required: ["id", "edits"]),
            LoomToolSpec(name: "loom_revert_screen", description: "Goes back to the original screen (version 0, the same as loom_goto with version 0). The history is kept, so loom_redo brings the change back.", parameters: [("id", "string", "screen id")], required: ["id"]),
            LoomToolSpec(name: "loom_history", description: "Lists the versions of a screen (or of components) with the user's request, date and a short summary; version 0 is the original. Returns {current, versions}.", parameters: [("id", "string", "screen id, or components for the user component library")], required: ["id"]),
            LoomToolSpec(name: "loom_undo", description: "Steps a screen back to its previous version and installs it live. Returns {diff, version, versions, canUndo, canRedo}.", parameters: [("id", "string", "screen id, or components"), ("steps", "integer", "how many versions back, default 1")], required: ["id"]),
            LoomToolSpec(name: "loom_redo", description: "Steps a screen forward to the version an undo left and installs it live. A new change after an undo drops the versions ahead of it. Returns {diff, version, versions, canUndo, canRedo}.", parameters: [("id", "string", "screen id, or components"), ("steps", "integer", "how many versions forward, default 1")], required: ["id"]),
            LoomToolSpec(name: "loom_goto", description: "Installs one version from loom_history live; version 0 is the original screen. Returns {diff, version, versions, canUndo, canRedo}.", parameters: [("id", "string", "screen id, or components"), ("version", "integer", "a version number from loom_history")], required: ["id", "version"]),
        ]
    }

    static var componentEditingSpecs: [LoomToolSpec] {
        [
            LoomToolSpec(name: "loom_read_components", description: "Returns the user component library (components.loom) and the host prelude's shared constants with their values. The library follows the prelude in every override and, where the host recompiles its screens with it, in every screen that is not locked or sensitive.", parameters: [], required: []),
            LoomToolSpec(name: "loom_write_components", description: "Checks and replaces the user component library. It may redefine a prelude constant (let pageInset = 24) or a prelude component; the later definition wins. Changing a shared constant is the preferred way to change spacing everywhere. Every installed library is a version that loom_undo, loom_redo and loom_goto reach with the id components. dry_run returns the diff without writing.", parameters: [("source", "string", "Loom source with constant and component declarations only"), ("request", "string", "what the user asked for, kept with the version"), ("dry_run", "boolean", "check and return the diff without writing")], required: ["source"]),
            LoomToolSpec(name: "loom_revert_components", description: "Goes back to no user component library (version 0 of components, the same as loom_goto with version 0), so every screen uses the host prelude again. The history is kept, so loom_redo brings the library back.", parameters: [], required: []),
        ]
    }

    func reviewChange(id: String, original: String, source: String, into report: inout [String: Any]) -> Bool {
        report["renderCheck"] = "skipped"
        report["note"] = "Render check did not run on this platform."
        return true
    }

    override func dispatch(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
        switch name {
        case "loom_write_screen", "loom_edit_screen":
            let id = try screenId(args)
            let source = try name == "loom_write_screen" ? string(args, "source") : patched(id: id, args["edits"])
            var report = try check(source, id: id)
            report["installed"] = false
            guard report["errors"] == nil, report["contract"] == nil else { return report }
            let original = editingHost.draft(of: id) ?? editingHost.source(of: id)
            if editingHost.moduleImporters(of: id) == nil, let original {
                guard reviewChange(id: id, original: original, source: source, into: &report) else { return report }
            }
            guard args["dry_run"] as? Bool != true else { return report }
            guard original == (editingHost.draft(of: id) ?? editingHost.source(of: id)) else { throw LoomToolError("Screen changed during validation") }
            if args["apply"] as? Bool != true, editingHost.writeDraft(id: id, source: source) {
                return LoomEditingTools.drafted(id, report: report)
            }
            try editingHost.writeScreen(id: id, source: source, request: (args["request"] as? String) ?? "")
            var installed = applied(id, diff: report["diff"])
            installed["changes"] = report["changes"]
            installed["transaction"] = report["transaction"]
            if let renderCheck = report["renderCheck"] { installed["renderCheck"] = renderCheck }
            if let note = report["note"] { installed["note"] = note }
            return installed
        case "loom_revert_screen":
            let id = try screenId(args)
            let before = editingHost.source(of: id) ?? ""
            try editingHost.revertScreen(id: id)
            return applied(id, diff: LoomEditingTools.shortDiff(from: before, to: editingHost.source(of: id) ?? "", name: id))
        case "loom_history":
            return try editingHost.history(id: try historyId(args)).report
        case "loom_undo", "loom_redo", "loom_goto":
            let id = try historyId(args)
            if name == "loom_goto", let element = args["element"] as? String {
                guard let current = editingHost.source(of: id), editingHost.draft(of: id) == nil else { throw LoomToolError("Save the screen first") }
                var edit = ["op": "restore", "element": element, "prior": try historical(id, args, "version")]
                edit["property"] = args["property"] as? String
                let source = try (LoomCompilation.editSource ?? LoomElementSource.edit)(current, edit)
                return try dispatch("loom_edit_screen", ["id": id, "edits": [["old": current, "new": source]], "request": "Restore " + element, "apply": true])
            }
            if args["property"] != nil { throw LoomToolError("Specify an element to restore") }
            let move: LoomOverrideHistory.Move
            switch name {
            case "loom_undo": move = .undo(try count(args, "steps") ?? 1)
            case "loom_redo": move = .redo(try count(args, "steps") ?? 1)
            default:
                guard let version = try count(args, "version") else { throw LoomToolError("missing version; see loom_history") }
                move = .goto(version)
            }
            let moved = try editingHost.moveHistory(id: id, move)
            var out = moved.history.cursor
            out["diff"] = moved.diff
            return out
        case "loom_read_components":
            let source = editingHost.components()
            return ["source": source, "constants": LoomEditingTools.constantsReport(prelude: editingHost.prelude, components: source)]
        case "loom_write_components":
            let source = try string(args, "source")
            do {
                let libraries = editingHost.overrideLibraries
                let document = try LoomCompilation.document(source + "\nText(\"\")", prelude: editingHost.prelude, libraries: libraries, trust: editingHost.overrideTrust)
                if let problem = libraries.violation(document, trust: editingHost.overrideTrust) { throw LoomToolError(problem) }
                let asPrelude = try LoomCompilation.document("Text(\"\")", prelude: [editingHost.prelude, source].compactMap { $0 }.joined(separator: "\n"), libraries: libraries, trust: editingHost.overrideTrust)
                if let problem = libraries.violation(asPrelude, trust: editingHost.overrideTrust) { throw LoomToolError(problem) }
            } catch { throw LoomToolError("components do not compile: \(error)") }
            if args["dry_run"] as? Bool == true {
                let diff = LoomTextMerge.unifiedDiff(from: editingHost.components(), to: source, name: "components.loom") ?? ""
                return ["written": false, "components": LoomSyntax.components(source).map { $0.name }, "constants": LoomEditingTools.constants(in: source).map { $0.name }, "diff": diff]
            }
            let before = editingHost.components()
            try editingHost.writeComponents(source, request: (args["request"] as? String) ?? "")
            return applied(LoomOverrideHistory.componentsID, diff: LoomEditingTools.shortDiff(from: before, to: editingHost.components(), name: LoomOverrideHistory.componentsID))
        case "loom_revert_components":
            let before = editingHost.components()
            try editingHost.revertComponents()
            return applied(LoomOverrideHistory.componentsID, diff: LoomEditingTools.shortDiff(from: before, to: editingHost.components(), name: LoomOverrideHistory.componentsID))
        default:
            return try super.dispatch(name, args)
        }
    }

    func applied(_ id: String, diff: Any?) -> [String: Any] {
        var out = (try? editingHost.history(id: id))?.cursor ?? [:]
        out["diff"] = diff as? String ?? ""
        return out
    }

    func historical(_ id: String, _ args: [String: Any], _ key: String) throws -> String {
        guard let number = try count(args, key) else { throw LoomToolError("Missing " + key) }
        if number == 0, let source = editingHost.bundledSource(of: id) { return source }
        guard let version = try editingHost.history(id: id).version(number) else { throw LoomToolError("No such version") }
        return version.source
    }

    func historyId(_ args: [String: Any]) throws -> String {
        let id = try string(args, "id")
        guard id != LoomOverrideHistory.componentsID else { return id }
        let screen = try screenId(args)
        if let problem = editingHost.changeRefusal(id: screen) { throw LoomToolError(problem) }
        return screen
    }

    public static func componentsProblem(_ source: String, host: LoomReadingHost) -> String? {
        do {
            let libraries = host.overrideLibraries
            let document = try LoomCompilation.document(source + "\nText(\"\")", prelude: host.prelude, libraries: libraries, trust: host.overrideTrust)
            if let problem = libraries.violation(document, trust: host.overrideTrust) { return problem }
            let asPrelude = try LoomCompilation.document("Text(\"\")", prelude: [host.prelude, source].compactMap { $0 }.joined(separator: "\n"), libraries: libraries, trust: host.overrideTrust)
            return libraries.violation(asPrelude, trust: host.overrideTrust)
        } catch {
            return "components do not compile: \(error)"
        }
    }

    public static func constants(in source: String?) -> [(name: String, value: String)] {
        var found: [(name: String, value: String)] = []
        for line in (source ?? "").split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) where line.hasPrefix("let ") {
            let declaration = line.dropFirst(4)
            guard let equals = declaration.firstIndex(of: "=") else { continue }
            let name = declaration[..<equals].trimmingCharacters(in: .whitespaces)
            let value = declaration[declaration.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard let first = name.first, first.isLetter || first == "_", name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), !value.isEmpty else { continue }
            found.append((name, value))
        }
        return found
    }

    static func constantsReport(prelude: String?, components: String) -> [[String: String]] {
        let overridden = Dictionary(constants(in: components).map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
        return constants(in: prelude).map { constant in
            var entry = ["name": constant.name, "value": constant.value]
            if let value = overridden[constant.name] { entry["user"] = value }
            return entry
        }
    }

    static let maxDiffLines = LoomPortableAST.maxDiffLines

    static func shortDiff(from old: String, to new: String, name: String) -> String {
        LoomPortableAST.shortDiff(from: old, to: new, name: name)
    }

    static let maxEdits = LoomPortableAST.maxEdits

    static func drafted(_ id: String, report: [String: Any]) -> [String: Any] {
        var out: [String: Any] = ["installed": false, "draft": true, "id": id,
                                  "note": "Saved as the unapplied change in the open editor. The user applies it with Run; to apply it yourself when asked, call again with apply true."]
        out["transaction"] = report["transaction"]
        out["changes"] = report["changes"]
        out["diff"] = report["diff"]
        return out
    }

    static func apply(_ edits: [[String: Any]], to base: String) throws -> String {
        try LoomPortableAST.apply(edits, to: base)
    }
}
