#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(ucrt)
import ucrt
#endif
import Foundation
import LoomCompiler
import LoomCore
import LoomUI

public struct LoomPortableCommandLine {
    public struct Result: Equatable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String

        public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    public struct ProfileSelection {
        public let profile: LoomHostProfile
        public let usesPrelude: Bool

        public init(profile: LoomHostProfile, usesPrelude: Bool) {
            self.profile = profile
            self.usesPrelude = usesPrelude
        }
    }

    public static let noPreludeText = "No host profile is loaded, so there are no prelude components. The built-in views are listed in `loomc docs reference`. A host's prelude comes with its profile: pass `--profile <dir>`, a folder written by `loomc export-profile`, or use the host's own loomc.\n"

    public static func usage(command: String = "loomc", preludeFlags: [String] = ["--host-prelude"]) -> String {
        let flags = preludeFlags.map { "[\($0)]" }.joined(separator: " ")
        return """
        usage:
          \(command) input.loom [-o output.loomb] \(flags) [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]... [--dump] [--skip-modules]
          \(command) check [screen|file|dir] [--repo <dir>] [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]... [--trust untrusted|user|app] [--json]
          \(command) contract-test [component] [--profile <dir>] [--contracts <file.json>] [--prelude <file.loom>] [--reference <file.loom>] [--json]
          \(command) graph <screen|component|lib.fn> [--offset n] [--limit n] [--repo <dir>] [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]... [--trust untrusted|user|app] [--json]
          \(command) diff <before.json> <after.json> [--points n] [--color n] [--json]
          \(command) find <visible text> [--repo <dir>] [--profile <dir>] [--json]
          \(command) ast <screen> '<JSON edit array>' [--output path] [--repo <dir>] [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]... [--trust untrusted|user|app] [--json]
          \(command) tools [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]...
          \(command) tool <name> ['<json args>'] [--repo <dir>] [--overrides <dir>] [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]...
          \(command) fuzz [--seconds N] [--seed S] [--targets decoder,compiler,vm,runtime,json,regex,date,modelPayload,audioPayload,gltf,shader,spelling] [--out dir] [--repo <dir>]
          \(command) new <screen|component|plugin> [path] [--json]
          \(command) export-profile <dir> \(flags) [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]...
          \(command) docs [topic|Name|search text|grep text|id] [--repo <dir>] [--profile <dir>] [--prelude <file.loom>] [--library <manifest.json>]... [--json]

        """
    }

    public static func option(_ name: String, in args: [String]) -> String? {
        args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    public static func options(_ name: String, in args: [String]) -> [String] {
        args.indices.compactMap { args[$0] == name && $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    public static func docsWords(in args: [String]) -> [String] {
        let valueOptions = ["--repo", "--overrides", "--out", "--profile", "--prelude", "--library"]
        return args.indices.dropFirst(2).filter { !args[$0].hasPrefix("--") && !valueOptions.contains(args[$0 - 1]) }.map { args[$0] }
    }

    private static func resolvePath(_ raw: String, relativeTo directory: URL) -> URL {
        URL(fileURLWithPath: raw, relativeTo: directory)
    }

    public static func applyProfileOptions(args: [String], base: LoomHostProfile, preludeFlags: [String] = ["--host-prelude"], currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)) throws -> ProfileSelection {
        var profile = base
        let preludeFile = option("--prelude", in: args)
        let manifests = options("--library", in: args)
        if let directory = option("--profile", in: args) {
            do {
                profile = try LoomHostProfileFile.load(resolvePath(directory, relativeTo: currentDirectory)).with(tooling: profile.tooling)
            } catch {
                throw LoomToolError("\(directory): \(error)")
            }
            if preludeFile == nil && manifests.isEmpty {
                return ProfileSelection(profile: profile, usesPrelude: true)
            }
        }
        guard preludeFile != nil || !manifests.isEmpty else {
            return ProfileSelection(profile: profile, usesPrelude: preludeFlags.contains(where: args.contains))
        }
        let prelude: String?
        if let preludeFile {
            guard let text = try? String(contentsOf: resolvePath(preludeFile, relativeTo: currentDirectory), encoding: .utf8) else {
                throw LoomToolError("\(preludeFile): cannot read the prelude")
            }
            prelude = text
        } else {
            prelude = profile.prelude
        }
        var declared: [LoomLibrary] = []
        for manifest in manifests {
            do {
                declared.append(try LoomLibraryManifest.load(resolvePath(manifest, relativeTo: currentDirectory)))
            } catch {
                throw LoomToolError("\(manifest): \(error)")
            }
        }
        let baseProfile = profile
        var merged = LoomHostProfile(
            name: baseProfile.name,
            prelude: { prelude },
            preludeDocs: { baseProfile.preludeDocs },
            docs: baseProfile.docs,
            libraries: {
                let libraries = baseProfile.libraries()
                for library in declared where libraries.libraries[library.name] == nil { libraries.declare(library) }
                return libraries
            },
            tooling: baseProfile.tooling,
            iconTable: baseProfile.iconTable
        )
        merged.contractNames = baseProfile.contractNames
        merged.previewContracts = baseProfile.previewContracts
        merged.referencePrelude = baseProfile.referencePrelude
        return ProfileSelection(profile: merged, usesPrelude: true)
    }

    public static func exportProfile(to directory: String, profile: LoomHostProfile, currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)) -> Result {
        do {
            try LoomHostProfileFile.write(profile, to: resolvePath(directory, relativeTo: currentDirectory))
            return Result(exitCode: 0, stdout: "\(directory): \(profile.name) profile\n")
        } catch {
            return Result(exitCode: 1, stderr: "\(directory): \(error)\n")
        }
    }

    public static func lookupDocs(topic: String?, profile: LoomHostProfile, repositoryRoot: URL?, components: String? = nil, vocabulary: LoomDocs.HostVocabulary = LoomDocs.HostVocabulary(), libraries: LoomLibraries? = nil, wantsJSON: Bool = false) -> Result {
        let previousProfile = LoomHostProfile.current
        let previousRoot = LoomDocs.repositoryRoot
        LoomHostProfile.current = profile
        LoomDocs.repositoryRoot = repositoryRoot
        defer {
            LoomHostProfile.current = previousProfile
            LoomDocs.repositoryRoot = previousRoot
        }
        guard let topic, !topic.isEmpty else {
            if wantsJSON { return Result(exitCode: 0, stdout: jsonString(["ok": true, "topics": LoomDocs.topics]) + "\n") }
            return Result(exitCode: 0, stdout: "topics: \(LoomDocs.topics.joined(separator: ", "))\n")
        }
        let activeLibraries = libraries ?? profile.libraries()
        let topicText: (String) -> String? = { name in
            LoomDocs.text(name, prelude: profile.prelude, components: name == "reference" ? components : nil, host: vocabulary, libraries: activeLibraries)
        }
        let whole = topicText(topic) ?? (topic == "prelude" ? noPreludeText : nil)
        let resolved = whole.map { LoomDocs.bounded(topic, $0) } ?? LoomDocs.lookup(topic, generatedTopic: topicText)
        guard let text = resolved else {
            return failureResult(LoomToolError("nothing named \(topic) in the docs; \"search \(topic)\" finds lines that mention it. Topics: \(LoomDocs.topics.joined(separator: ", ")); also a view, modifier or function name, \"<topic> <heading>\" or \"search <words>\""), wantsJSON: wantsJSON)
        }
        if wantsJSON { return Result(exitCode: 0, stdout: jsonString(["ok": true, "topic": topic, "text": text]) + "\n") }
        let formatted = text.hasSuffix("\n") ? text : text + "\n"
        return Result(exitCode: 0, stdout: formatted)
    }

    private static func wouldOverwriteSource(_ input: URL, with output: URL) throws -> Bool {
        let destination = output.resolvedFile
        if input == destination { return true }
        let files = FileManager.default
        guard files.fileExists(atPath: destination.path) else { return false }
        let source = try files.attributesOfItem(atPath: input.path)
        let target = try files.attributesOfItem(atPath: destination.path)
        guard let inode = source[.systemFileNumber] as? NSNumber, inode.uint64Value != 0,
              let device = source[.systemNumber] as? NSNumber else { return false }
        return inode == (target[.systemFileNumber] as? NSNumber) && device == (target[.systemNumber] as? NSNumber)
    }

    public static func compileDocument(args: [String], profile: LoomHostProfile, usesPrelude: Bool, theme: LoomThemeVocabulary? = nil, currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)) -> Result {
        let outputFlags = args.dropFirst(2).indices.filter { args[$0] == "-o" }
        let output: URL?
        if let index = outputFlags.first {
            guard outputFlags.count == 1, index + 1 < args.count, !args[index + 1].isEmpty,
                  !args[index + 1].hasPrefix("-") else {
                return Result(exitCode: 2, stderr: "-o requires exactly one output path\n")
            }
            output = resolvePath(args[index + 1], relativeTo: currentDirectory)
        } else {
            output = nil
        }

        let inputArgument = args[1]
        let input = resolvePath(inputArgument, relativeTo: currentDirectory).resolvedFile
        var warningsOutput = ""
        do {
            let source = try String(contentsOf: input, encoding: .utf8)
            let base = input.deletingLastPathComponent()
            let modules = LoomModules.fileResolver(root: LoomScreenBuild.moduleRoot(from: base))
            var doc: Document
            do {
                doc = try LoomCompiler.compile(
                    source,
                    prelude: usesPrelude ? profile.prelude : nil,
                    libraries: usesPrelude ? profile.libraries() : nil,
                    trust: .app,
                    resources: LoomSVG.fileResolver(base: base),
                    modules: modules,
                    sourceID: input.path,
                    theme: theme,
                    warnings: { warningsOutput += "\($0.file ?? inputArgument):\($0) (warning)\n" }
                )
            } catch let error as CompileError where error.isViewlessModule && args.contains("--skip-modules") {
                return Result(exitCode: 0, stdout: "\(inputArgument): module\n", stderr: warningsOutput)
            }
            try LoomShaderBuild.embedLibrary(&doc, file: inputArgument)
            doc = doc.withoutUnusedExpressions()
            let data = doc.encoded()
            do {
                _ = try Document(data: data, limits: .bundled)
            } catch {
                return Result(exitCode: 1, stderr: warningsOutput + "\(inputArgument): does not decode with the bundled limits (maxDepth \(DecodeLimits.bundled.maxDepth)): \(error)\n")
            }
            if let output {
                guard try !wouldOverwriteSource(input, with: output) else {
                    return Result(exitCode: 2, stderr: warningsOutput + "the output path would overwrite the input source\n")
                }
                try data.write(to: output)
            }
            var stdout = ""
            if args.contains("--dump") {
                stdout += "title: \(doc.title)\n"
                for (i, s) in doc.state.enumerated() { stdout += "state[\(i)] \(s.name) = \(s.initial.text)\n" }
                for (i, e) in doc.exprs.enumerated() { stdout += "expr[\(i)] deps=\(e.deps.slots) \(e.code)\n" }
                for (i, a) in doc.actions.enumerated() { stdout += "action[\(i)] \(a.ops)\n" }
                for (i, n) in doc.nodes.enumerated() { stdout += "node[\(i)] \(n.kind) children=\(n.children) props=\(n.props.map { "\($0.key)=\($0.value)" })\n" }
            }
            stdout += "\(inputArgument): \(doc.nodes.count) nodes, \(doc.exprs.count) exprs, \(doc.actions.count) actions, \(data.count) bytes\n"
            return Result(exitCode: 0, stdout: stdout, stderr: warningsOutput)
        } catch let error as CompileError {
            let excerpt = error.file == nil ? (try? String(contentsOf: input, encoding: .utf8)).flatMap { error.excerpt(in: $0) } : nil
            return Result(exitCode: 1, stderr: warningsOutput + "\(error.file ?? inputArgument):\(error)\n\(excerpt.map { $0 + "\n" } ?? "")")
        } catch {
            return Result(exitCode: 1, stderr: warningsOutput + "\(inputArgument):\(error)\n")
        }
    }

    public static func run(_ arguments: [String], host: LoomHostProfile = .current, command: String = "loomc", preludeFlags: [String] = ["--host-prelude"], currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)) -> Result {
        guard arguments.count >= 2 else {
            return Result(exitCode: 2, stderr: usage(command: command, preludeFlags: preludeFlags))
        }
        switch arguments[1] {
        case "help", "--help", "-h":
            return Result(exitCode: 0, stdout: usage(command: command, preludeFlags: preludeFlags))
        case "check":
            return runCheck(Array(arguments.dropFirst(2)), host: host, command: command, currentDirectory: currentDirectory)
        case "contract-test":
            return runContracts(Array(arguments.dropFirst(2)), host: host, command: command, currentDirectory: currentDirectory)
        case "graph":
            return runGraph(Array(arguments.dropFirst(2)), host: host, command: command, currentDirectory: currentDirectory)
        case "diff":
            return runDiff(Array(arguments.dropFirst(2)), command: command, currentDirectory: currentDirectory)
        case "find":
            return runFind(Array(arguments.dropFirst(2)), host: host, command: command, currentDirectory: currentDirectory)
        case "ast":
            return runAST(Array(arguments.dropFirst(2)), host: host, command: command, currentDirectory: currentDirectory)
        case "tools", "tool":
            return runTool(arguments[1], Array(arguments.dropFirst(2)), host: host, command: command, preludeFlags: preludeFlags, currentDirectory: currentDirectory)
        case "new":
            return runNew(Array(arguments.dropFirst(2)), command: command, currentDirectory: currentDirectory)
        case "export-profile":
            guard arguments.count >= 3, !arguments[2].hasPrefix("-") else {
                return Result(exitCode: 2, stderr: usage(command: command, preludeFlags: preludeFlags))
            }
            do {
                let selection = try applyProfileOptions(args: arguments, base: host, preludeFlags: preludeFlags, currentDirectory: currentDirectory)
                return exportProfile(to: arguments[2], profile: selection.profile, currentDirectory: currentDirectory)
            } catch {
                return Result(exitCode: 1, stderr: "\(error)\n")
            }
        case "docs":
            let wantsJSON = arguments.contains("--json")
            do {
                let selection = try applyProfileOptions(args: arguments, base: host, preludeFlags: preludeFlags, currentDirectory: currentDirectory)
                let root = option("--repo", in: arguments).map { resolvePath($0, relativeTo: currentDirectory) }
                    ?? selection.profile.tooling.repositoryRoot(from: currentDirectory, levels: 8)
                let words = docsWords(in: arguments)
                let topic = words.isEmpty ? nil : words.joined(separator: " ")
                return lookupDocs(topic: topic, profile: selection.profile, repositoryRoot: root, wantsJSON: wantsJSON)
            } catch {
                return failureResult(error, wantsJSON: wantsJSON)
            }
        default:
            do {
                let selection = try applyProfileOptions(args: arguments, base: host, preludeFlags: preludeFlags, currentDirectory: currentDirectory)
                let previous = LoomHostProfile.current
                LoomHostProfile.current = selection.profile
                defer { LoomHostProfile.current = previous }
                return compileDocument(args: arguments, profile: selection.profile, usesPrelude: selection.usesPrelude, currentDirectory: currentDirectory)
            } catch {
                return Result(exitCode: 1, stderr: "\(error)\n")
            }
        }
    }

    package struct ParsedArguments {
        let wantsJSON: Bool
        package let positionals: [String]
        package let values: [String: String]
        let libraries: [String]
    }

    package struct ResolvedEnvironment {
        package let profile: LoomHostProfile
        package let libraries: [LoomLibrary]
        package let trust: LoomTrust
        package let root: URL?
    }

    package static func parseSubcommand(
        _ subcommand: String,
        arguments: [String],
        allowed: Set<String>,
        repeatable: Set<String> = ["--library"],
        command: String
    ) throws -> ParsedArguments {
        let wantsJSON = arguments.contains("--json")
        var positionals: [String] = []
        var values: [String: String] = [:]
        var libraries: [String] = []
        var args = arguments.filter { $0 != "--json" }[...]
        while let arg = args.popFirst() {
            if allowed.contains(arg) {
                let isRepeatable = repeatable.contains(arg)
                guard (isRepeatable || values[arg] == nil), let value = args.popFirst(), !value.hasPrefix("--") else {
                    throw LoomToolError("\(arg) requires one value")
                }
                if arg == "--library" {
                    libraries.append(value)
                } else {
                    values[arg] = value
                }
            } else if arg.hasPrefix("-") {
                throw LoomToolError("unknown option \(arg) for \(command) \(subcommand)")
            } else {
                positionals.append(arg)
            }
        }
        return ParsedArguments(wantsJSON: wantsJSON, positionals: positionals, values: values, libraries: libraries)
    }

    package static func resolveEnvironment(
        _ parsed: ParsedArguments,
        host: LoomHostProfile,
        currentDirectory: URL
    ) throws -> ResolvedEnvironment {
        let trust = try parsed.values["--trust"].map { name in
            guard let value = LoomTrust.allCases.first(where: { $0.name == name }) else {
                throw LoomToolError("--trust takes untrusted, user or app")
            }
            return value
        } ?? .app
        var profile = try parsed.values["--profile"].map {
            try LoomHostProfileFile.load(resolvePath($0, relativeTo: currentDirectory)).with(tooling: host.tooling)
        } ?? host
        if let preludeFile = parsed.values["--prelude"] {
            guard let text = try? String(contentsOf: resolvePath(preludeFile, relativeTo: currentDirectory), encoding: .utf8) else {
                throw LoomToolError("\(preludeFile): cannot read the prelude")
            }
            let baseProfile = profile
            var updated = LoomHostProfile(
                name: baseProfile.name,
                prelude: { text },
                preludeDocs: { baseProfile.preludeDocs },
                docs: baseProfile.docs,
                libraries: { baseProfile.libraries() },
                tooling: baseProfile.tooling,
                iconTable: baseProfile.iconTable
            )
            updated.contractNames = baseProfile.contractNames
            updated.previewContracts = baseProfile.previewContracts
            updated.referencePrelude = baseProfile.referencePrelude
            profile = updated
        }
        let libraries = try parsed.libraries.map { try LoomLibraryManifest.load(resolvePath($0, relativeTo: currentDirectory)) }
        let root = parsed.values["--repo"].map { resolvePath($0, relativeTo: currentDirectory).standardizedFile }
            ?? profile.tooling.repositoryRoot(from: currentDirectory, levels: 8)
        return ResolvedEnvironment(profile: profile, libraries: libraries, trust: trust, root: root)
    }

    private static func jsonString(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func failureResult(_ error: Error, wantsJSON: Bool) -> Result {
        let message = String(describing: error)
        if wantsJSON {
            return Result(exitCode: 1, stdout: jsonString(["ok": false, "error": message]) + "\n")
        }
        return Result(exitCode: 1, stderr: message + "\n")
    }

    private static func runNew(_ arguments: [String], command: String, currentDirectory: URL) -> Result {
        let wantsJSON = arguments.contains("--json")
        do {
            let parsed = try parseSubcommand("new", arguments: arguments, allowed: ["--repo"], command: command)
            guard (1...2).contains(parsed.positionals.count) else {
                if wantsJSON { throw LoomToolError("wrong number of arguments for \(command) new. Run \(command) help.") }
                return Result(exitCode: 2, stderr: "Usage: \(command) new <screen|component|plugin> [path] [--json]\n")
            }
            let paths = try LoomScaffold.create(kind: parsed.positionals[0], path: parsed.positionals.dropFirst().first, in: currentDirectory).map(\.path)
            if wantsJSON {
                return Result(exitCode: 0, stdout: jsonString(["ok": true, "files": paths]) + "\n")
            }
            return Result(exitCode: 0, stdout: "Created \(paths.joined(separator: ", "))\n")
        } catch {
            return failureResult(error, wantsJSON: wantsJSON)
        }
    }

    private static func runCheck(_ arguments: [String], host: LoomHostProfile, command: String, currentDirectory: URL) -> Result {
        let wantsJSON = arguments.contains("--json")
        do {
            let parsed = try parseSubcommand(
                "check",
                arguments: arguments,
                allowed: ["--repo", "--profile", "--prelude", "--library", "--trust"],
                command: command
            )
            guard parsed.positionals.count <= 1 else {
                throw LoomToolError("wrong number of arguments for \(command) check. Run \(command) help.")
            }
            let env = try resolveEnvironment(parsed, host: host, currentDirectory: currentDirectory)
            let path = try parsed.positionals.first.map {
                try LoomPortableCheck.resolveScreen($0, root: env.root, currentDirectory: currentDirectory)
            }
            let report = try LoomPortableCheck.check(
                path: path,
                root: env.root,
                currentDirectory: currentDirectory,
                profile: env.profile,
                libraries: env.libraries,
                trust: env.trust
            )
            if wantsJSON {
                return Result(exitCode: report.ok ? 0 : 1, stdout: String(decoding: report.json, as: UTF8.self) + "\n")
            }
            return Result(exitCode: report.ok ? 0 : 1, stdout: report.message + "\n")
        } catch {
            return failureResult(error, wantsJSON: wantsJSON)
        }
    }

    private static func runContracts(_ arguments: [String], host: LoomHostProfile, command: String, currentDirectory: URL) -> Result {
        do {
            let parsed = try parseSubcommand("contract-test", arguments: arguments,
                                             allowed: ["--profile", "--contracts", "--prelude", "--reference"], command: command)
            guard parsed.positionals.count <= 1 else { throw LoomToolError("Expected at most one component name") }
            let profile = try resolveEnvironment(parsed, host: host, currentDirectory: currentDirectory).profile
            var catalog = try parsed.values["--contracts"].map {
                try LoomHostProfileFile.loadContracts(resolvePath($0, relativeTo: currentDirectory))
            } ?? profile.previewContracts
            if let name = parsed.positionals.first {
                guard let contract = catalog[name] else { throw LoomToolError("Unknown component \(name)") }
                catalog = [name: contract]
            }
            let reference = try parsed.values["--reference"].map {
                try String(contentsOf: resolvePath($0, relativeTo: currentDirectory), encoding: .utf8)
            } ?? profile.referencePrelude?()
            var report = try LoomContractTests.run(catalog, prelude: profile.prelude ?? "", reference: reference) {
                LoomContractTests.viewHost($0)
            }
            let passed = report["passed"] as? Bool == true
            if parsed.wantsJSON { report["ok"] = passed }
            return Result(exitCode: passed ? 0 : 1, stdout: jsonString(report) + "\n")
        } catch {
            return failureResult(error, wantsJSON: arguments.contains("--json"))
        }
    }

    private static func runGraph(_ arguments: [String], host: LoomHostProfile, command: String, currentDirectory: URL) -> Result {
        let wantsJSON = arguments.contains("--json")
        do {
            let parsed = try parseSubcommand(
                "graph",
                arguments: arguments,
                allowed: ["--repo", "--profile", "--prelude", "--library", "--trust", "--limit", "--offset"],
                command: command
            )
            guard parsed.positionals.count == 1 else {
                throw LoomToolError("wrong number of arguments for \(command) graph. Run \(command) help.")
            }
            guard let limit = Int(parsed.values["--limit"] ?? "80") else {
                throw LoomToolError("--limit takes an integer")
            }
            guard let offset = Int(parsed.values["--offset"] ?? "0") else {
                throw LoomToolError("--offset takes an integer")
            }
            let env = try resolveEnvironment(parsed, host: host, currentDirectory: currentDirectory)
            guard let root = env.root else {
                throw LoomToolError("A project root is required")
            }
            let graph = try LoomProjectGraph.graph(
                parsed.positionals[0],
                root: root,
                profile: env.profile,
                libraries: env.libraries,
                trust: env.trust,
                limit: limit,
                offset: offset
            )
            if wantsJSON {
                return Result(exitCode: 0, stdout: jsonString(graph.merging(["ok": true]) { _, ok in ok }) + "\n")
            }
            return Result(exitCode: 0, stdout: jsonString(graph) + "\n")
        } catch {
            return failureResult(error, wantsJSON: wantsJSON)
        }
    }

    private static func runDiff(_ arguments: [String], command: String, currentDirectory: URL) -> Result {
        let wantsJSON = arguments.contains("--json")
        do {
            let parsed = try parseSubcommand(
                "diff",
                arguments: arguments,
                allowed: ["--points", "--color"],
                repeatable: [],
                command: command
            )
            guard parsed.positionals.count == 2 else {
                throw LoomToolError("wrong number of arguments for \(command) diff. Run \(command) help.")
            }
            guard let points = Double(parsed.values["--points"] ?? "0"), points.isFinite, points >= 0 else {
                throw LoomToolError("--points takes a finite nonnegative number")
            }
            guard let color = Int(parsed.values["--color"] ?? "0"), color >= 0 else {
                throw LoomToolError("--color takes a nonnegative integer")
            }
            let before = resolvePath(parsed.positionals[0], relativeTo: currentDirectory).standardizedFile
            let after = resolvePath(parsed.positionals[1], relativeTo: currentDirectory).standardizedFile
            let changes = try LoomPortableDiff.compare(before: before, after: after, points: points, color: color)
            if wantsJSON {
                return Result(exitCode: 0, stdout: jsonString(["ok": true, "changes": changes]) + "\n")
            }
            return Result(exitCode: 0, stdout: jsonString(changes) + "\n")
        } catch {
            return failureResult(error, wantsJSON: wantsJSON)
        }
    }

    private static func runFind(_ arguments: [String], host: LoomHostProfile, command: String, currentDirectory: URL) -> Result {
        let wantsJSON = arguments.contains("--json")
        do {
            let parsed = try parseSubcommand(
                "find",
                arguments: arguments,
                allowed: ["--repo", "--profile"],
                repeatable: [],
                command: command
            )
            let env = try resolveEnvironment(parsed, host: host, currentDirectory: currentDirectory)
            guard !parsed.positionals.isEmpty, let root = env.root else {
                throw LoomToolError("\(command) find requires visible text and a repository")
            }
            let strings = env.profile.tooling.stringsPath.map {
                LoomPortableCheck.loadStrings(root.appendingPathComponent($0))
            } ?? [:]
            let matches = try LoomPortableFind.find(
                parsed.positionals.joined(separator: " "),
                at: root,
                strings: strings,
                hostSources: env.profile.tooling.hostSourceDirectories
            )
            let ok = !matches.isEmpty
            if wantsJSON {
                return Result(exitCode: ok ? 0 : 1, stdout: jsonString(["ok": ok, "matches": matches.map(\.dictionary)]) + "\n")
            }
            let lines = matches.map(\.formattedText)
            let message = lines.isEmpty ? "No localization matches" : lines.joined(separator: "\n")
            return Result(exitCode: ok ? 0 : 1, stdout: message + "\n")
        } catch {
            return failureResult(error, wantsJSON: wantsJSON)
        }
    }

    private static func runAST(_ arguments: [String], host: LoomHostProfile, command: String, currentDirectory: URL) -> Result {
        let wantsJSON = arguments.contains("--json")
        do {
            let parsed = try parseSubcommand(
                "ast",
                arguments: arguments,
                allowed: ["--output", "--repo", "--profile", "--prelude", "--library", "--trust"],
                command: command
            )
            guard parsed.positionals.count == 2 else {
                throw LoomToolError("wrong number of arguments for \(command) ast. Run \(command) help.")
            }
            let env = try resolveEnvironment(parsed, host: host, currentDirectory: currentDirectory)
            let file = try LoomPortableCheck.resolveScreen(parsed.positionals[0], root: env.root, currentDirectory: currentDirectory)
            let edits = try JSONDecoder().decode([[String: String]].self, from: Data(parsed.positionals[1].utf8))
            let output = parsed.values["--output"].map { resolvePath($0, relativeTo: currentDirectory).standardizedFile }
            let edited = try LoomPortableAST.edit(
                file: file,
                edits: edits,
                output: output,
                profile: env.profile,
                libraries: env.libraries,
                trust: env.trust
            )
            if wantsJSON {
                return Result(exitCode: 0, stdout: jsonString(["ok": true, "diff": edited.diff, "source": edited.source]) + "\n")
            }
            let formatted = edited.diff.isEmpty || edited.diff.hasSuffix("\n") ? edited.diff : edited.diff + "\n"
            return Result(exitCode: 0, stdout: formatted)
        } catch {
            return failureResult(error, wantsJSON: wantsJSON)
        }
    }

    private static func runTool(_ subcommand: String, _ arguments: [String], host: LoomHostProfile, command: String, preludeFlags: [String], currentDirectory: URL) -> Result {
        do {
            let parsed = try parseSubcommand(
                subcommand,
                arguments: arguments,
                allowed: ["--repo", "--overrides", "--profile", "--prelude", "--library"],
                command: command
            )
            guard (subcommand == "tools" ? 0...0 : 1...2).contains(parsed.positionals.count) else {
                return Result(exitCode: 2, stderr: usage(command: command, preludeFlags: preludeFlags))
            }
            let env = try resolveEnvironment(parsed, host: host, currentDirectory: currentDirectory)
            let previous = (LoomHostProfile.current, LoomCompilation.compile, LoomCompilation.compileWithModules)
            defer { (LoomHostProfile.current, LoomCompilation.compile, LoomCompilation.compileWithModules) = previous }
            LoomHostProfile.current = try applyProfileOptions(args: arguments, base: host, preludeFlags: preludeFlags, currentDirectory: currentDirectory).profile
            LoomHostProfile.current.contractNames = env.profile.contractNames
            guard let name = parsed.positionals.first else {
                return Result(exitCode: 0, stdout: LoomEditingTools.schemas + "\n")
            }
            LoomCompilation.useCompiler { _ in nil }
            let overrides = parsed.values["--overrides"].map { resolvePath($0, relativeTo: currentDirectory) }
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Loom Screens")
            let editor = LoomEditingDirectoryHost(overrides: overrides, root: env.root, profile: env.profile, libraries: env.libraries)
            let output = LoomEditingTools(editing: editor).callJSON(name, parsed.positionals.dropFirst().first ?? "{}")
            return Result(exitCode: output.contains("\"ok\" : true") ? 0 : 1, stdout: output + "\n")
        } catch {
            return failureResult(error, wantsJSON: false)
        }
    }

    public static func main(_ arguments: [String] = CommandLine.arguments, host: LoomHostProfile = .current, command: String = "loomc", preludeFlags: [String] = ["--host-prelude"]) -> Never {
        let result = run(arguments, host: host, command: command, preludeFlags: preludeFlags)
        if !result.stderr.isEmpty {
            FileHandle.standardError.write(Data(result.stderr.utf8))
        }
        if !result.stdout.isEmpty {
            FileHandle.standardOutput.write(Data(result.stdout.utf8))
        }
        exit(result.exitCode)
    }
}
