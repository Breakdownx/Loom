import Foundation
import LoomCompiler
import LoomCore
@_spi(LoomTools) import LoomUI
@testable import LoomTools
import XCTest

final class PortableCheckTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loomc-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ name: String, _ content: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func parseJSON(_ text: String) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    private let lateRow = """
    import time
    state rows = [1, 2]
    state details = [:]
    ScrollView {
        List {
            for row in rows key row {
                if details[row] == nil {
                    Rect().frame(height: 24).onAppear { details[row] = await time.sleep(250) }
                } else {
                    Text("Ready").frame(height: 64)
                }
            }
        }
    }.frame(height: 200)
    VStack { for item in rows key item { Text(item) } }
    """

    func testOnlyCheckAndEditorValidationRunPerformanceWarnings() throws {
        let folder = try makeDirectory()
        _ = try write("late.loom", lateRow, in: folder)
        let compiled = LoomPortableCommandLine.run(["loomc", "late.loom", "-o", "late.loomb"], currentDirectory: folder)
        XCTAssertEqual(compiled.exitCode, 0, compiled.stderr)
        XCTAssertFalse(compiled.stderr.contains("This list row changes height"), compiled.stderr)
        XCTAssertTrue(compiled.stderr.contains("This for loop builds every row"), compiled.stderr)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("late.loomb").path))
        let checked = LoomPortableCommandLine.run(["loomc", "check", "late.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(checked.exitCode, 0, checked.stdout + checked.stderr)
        let issues = try XCTUnwrap(try parseJSON(checked.stdout)["issues"] as? [[String: Any]])
        XCTAssertEqual(issues.filter { ($0["message"] as? String)?.hasPrefix("This list row changes height") == true && ($0["severity"] as? String) == "warning" }.count, 1)
        let previous = LoomCompilation.lastWarnings
        defer { LoomCompilation.lastWarnings = previous }
        let plain = try LoomCompilation.inProcess(lateRow, prelude: nil, libraries: nil, trust: .app, modules: nil, sourceID: nil, moduleParseCache: nil, shaderError: { _ in nil })
        XCTAssertFalse(LoomCompilation.lastWarnings.contains { $0.message.hasPrefix("This list row changes height") })
        let (editor, warnings) = try LoomCompilation.capturingWarnings {
            try LoomCompilation.inProcess(lateRow, prelude: nil, libraries: nil, trust: .app, modules: nil, sourceID: nil, moduleParseCache: nil, shaderError: { _ in nil })
        }
        XCTAssertEqual(plain.document.encoded(), editor.document.encoded())
        XCTAssertEqual(warnings.filter { $0.message.hasPrefix("This list row changes height") }.count, 1)
    }

    func testCheckScaffoldedScreenAndJSONOutput() throws {
        let folder = try makeDirectory()
        let created = LoomPortableCommandLine.run(["loomc", "new", "screen", "demo.card"], currentDirectory: folder)
        XCTAssertEqual(created.exitCode, 0, created.stderr)

        let plain = LoomPortableCommandLine.run(["loomc", "check", "demo.card.loom"], currentDirectory: folder)
        XCTAssertEqual(plain.exitCode, 0, plain.stdout + plain.stderr)
        XCTAssertTrue(plain.stdout.hasPrefix("Checked 3/3 files (1 screens, 2 sidecars), 0 errors, 0 warnings"), plain.stdout)
        XCTAssertTrue(plain.stderr.isEmpty)

        let jsonResult = LoomPortableCommandLine.run(["loomc", "check", "demo.card.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(jsonResult.exitCode, 0, jsonResult.stdout + jsonResult.stderr)
        let payload = try parseJSON(jsonResult.stdout)
        XCTAssertEqual(payload["ok"] as? Bool, true)
        XCTAssertEqual(payload["files"] as? Int, 3)
        XCTAssertEqual(payload["checked"] as? Int, 3)
        XCTAssertGreaterThan(payload["nodes"] as? Int ?? 0, 0)
        XCTAssertEqual((payload["issues"] as? [[String: Any]])?.count, 0)
    }

    func testCheckBrokenScreenSkipsMockSidecarAndIncludesExcerpt() throws {
        let folder = try makeDirectory()
        _ = try write("broken.loom", "VStack { Text( }\n", in: folder)
        _ = try write("broken.mock.json", #"{"state":{"x":1}}"#, in: folder)

        let plain = LoomPortableCommandLine.run(["loomc", "check", "broken.loom"], currentDirectory: folder)
        XCTAssertEqual(plain.exitCode, 1)
        XCTAssertTrue(plain.stdout.hasPrefix("Checked 0/2 files (1 screens, 1 sidecars), 1 errors, 0 warnings, 1 skipped\n"), plain.stdout)
        XCTAssertTrue(plain.stdout.contains("^"), plain.stdout)

        let jsonResult = LoomPortableCommandLine.run(["loomc", "check", "broken.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(jsonResult.exitCode, 1)
        let payload = try parseJSON(jsonResult.stdout)
        XCTAssertEqual(payload["ok"] as? Bool, false)
        let issues = try XCTUnwrap(payload["issues"] as? [[String: Any]])
        XCTAssertEqual(issues.count, 2)
        XCTAssertEqual(issues[0]["severity"] as? String, "error")
        XCTAssertNotNil(issues[0]["line"] as? Int)
        XCTAssertEqual(issues[1]["severity"] as? String, "skipped")
        XCTAssertEqual(issues[1]["message"] as? String, "skipped: broken.loom does not compile")
    }

    func testCheckValidatesTestCommandsAndMockScenarios() throws {
        let folder = try makeDirectory()
        _ = try write("card.loom", "state title = \"Hi\"\nVStack { Text(title).id(\"t\") }\n", in: folder)
        _ = try write("card.test.loom", """
        test "bad order and command" {
            tap("t")
            scenario("dark")
            inventedStep("t")
        }
        """, in: folder)
        _ = try write("card.mock.json", #"{"state":{"missingSlot":1}}"#, in: folder)

        let result = LoomPortableCommandLine.run(["loomc", "check", "card.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(result.exitCode, 1)
        let payload = try parseJSON(result.stdout)
        let issues = try XCTUnwrap(payload["issues"] as? [[String: Any]])
        XCTAssertTrue(issues.contains { ($0["message"] as? String)?.contains("scenario must be the first step") == true && ($0["line"] as? Int) == 3 })
        XCTAssertTrue(issues.contains { ($0["message"] as? String)?.contains("unknown test command inventedStep") == true && ($0["line"] as? Int) == 4 })
        XCTAssertTrue(issues.contains { ($0["message"] as? String)?.contains("unknown scenario state slot missingSlot") == true })

        _ = try write("valid.loom", "state title = \"Hi\"\nVStack { Text(title).id(\"t\") }\n", in: folder)
        _ = try write("valid.mock.loom", """
        scenario "dark" {
            theme("dark")
            state(title: "Night")
        }
        """, in: folder)
        let validMockLoom = LoomPortableCommandLine.run(["loomc", "check", "valid.loom"], currentDirectory: folder)
        XCTAssertEqual(validMockLoom.exitCode, 0, validMockLoom.stdout + validMockLoom.stderr)
    }

    func testCheckSupportsTrustProfilePreludeRepeatableLibrariesAndCompanionIsolation() throws {
        let folder = try makeDirectory()
        _ = try write("host.json", """
        {"name": "host", "summary": "Host actions", "functions": [
          {"name": "host.ping", "parameters": [], "optional": 0, "kind": "action", "access": "public", "summary": "Any document"},
          {"name": "host.secret", "parameters": [], "optional": 0, "kind": "action", "access": "app", "summary": "App only"}
        ]}
        """, in: folder)
        _ = try write("extra.json", """
        {"name": "extra", "summary": "Extra pure helpers", "functions": [
          {"name": "extra.label", "parameters": [], "optional": 0, "kind": "pure", "access": "public", "summary": "Label"}
        ]}
        """, in: folder)
        _ = try write("open.loom", "import host\nimport extra\nVStack { Text(extra.label()); Button(\"Ping\") { host.ping() } }\n", in: folder)
        _ = try write("closed.loom", "import host\nButton(\"Secret\") { host.secret() }\n", in: folder)

        for trust in ["untrusted", "user", "app"] {
            let res = LoomPortableCommandLine.run(
                ["loomc", "check", "open.loom", "--library", "host.json", "--library", "extra.json", "--trust", trust, "--json"],
                currentDirectory: folder
            )
            XCTAssertEqual(res.exitCode, 0, "\(trust): \(res.stdout) \(res.stderr)")
        }

        XCTAssertEqual(LoomPortableCommandLine.run(["loomc", "check", "closed.loom", "--library", "host.json", "--trust", "app"], currentDirectory: folder).exitCode, 0)
        XCTAssertEqual(LoomPortableCommandLine.run(["loomc", "check", "closed.loom", "--library", "host.json", "--trust", "user"], currentDirectory: folder).exitCode, 1)
        XCTAssertEqual(LoomPortableCommandLine.run(["loomc", "check", "closed.loom", "--library", "host.json", "--trust", "untrusted"], currentDirectory: folder).exitCode, 1)

        let badTrust = LoomPortableCommandLine.run(["loomc", "check", "closed.loom", "--trust", "root"], currentDirectory: folder)
        XCTAssertEqual(badTrust.exitCode, 1)
        XCTAssertTrue(badTrust.stderr.contains("--trust takes untrusted, user or app"))

        let profileDir = folder.appendingPathComponent("profile")
        let hostLibrary = try LoomLibraryManifest.load(folder.appendingPathComponent("host.json"))
        try LoomHostProfileFile.write(
            LoomHostProfile(name: "Sample", prelude: { "component Badge(label) { Text(label) }\n" }, libraries: {
                LoomLibraries.standard.merged(with: LoomLibraries([hostLibrary]))
            }),
            to: profileDir
        )
        _ = try write("badge.loom", "import host\nVStack { Badge(label: \"New\"); Button(\"Ping\") { host.ping() } }\n", in: folder)
        XCTAssertEqual(LoomPortableCommandLine.run(["loomc", "check", "badge.loom"], currentDirectory: folder).exitCode, 1)
        XCTAssertEqual(
            LoomPortableCommandLine.run(["loomc", "check", "badge.loom", "--profile", "profile", "--trust", "user"], currentDirectory: folder).exitCode,
            0
        )

        let isolated = try makeDirectory()
        _ = try write("first.libraries.json", """
        {"name": "fixture", "summary": "Fixture", "functions": [
          {"name": "fixture.one", "parameters": [], "optional": 0, "kind": "pure", "access": "public", "summary": "One"}
        ]}
        """, in: isolated)
        _ = try write("first.loom", "import fixture\nText(fixture.one())\n", in: isolated)
        _ = try write("second.libraries.json", """
        {"name": "fixture", "summary": "Fixture", "functions": [
          {"name": "fixture.two", "parameters": [], "optional": 0, "kind": "pure", "access": "public", "summary": "Two"}
        ]}
        """, in: isolated)
        _ = try write("second.loom", "import fixture\nText(fixture.two())\n", in: isolated)
        let batch = LoomPortableCommandLine.run(["loomc", "check", ".", "--json"], currentDirectory: isolated)
        XCTAssertEqual(batch.exitCode, 0, batch.stdout + batch.stderr)
        let batchPayload = try parseJSON(batch.stdout)
        XCTAssertEqual(batchPayload["checked"] as? Int, 2)
    }

    func testCheckViewlessModuleRepoScreenIDAndPortableStringsParsing() throws {
        let parsed = LoomPortableCheck.parseStrings("""
        /* header comment */
        "Demo.Title" = "Catalog \\"Heading\\"\\nLine 2";
        SimpleKey = "Plain \\u0041";
        """)
        XCTAssertEqual(parsed["Demo.Title"], "Catalog \"Heading\"\nLine 2")
        XCTAssertEqual(parsed["SimpleKey"], "Plain A")

        let repo = try makeDirectory()
        _ = try write("packages/Demo/Sources/Demo/Loom/helpers.loom", "component Chip(label) { Text(label) }\n", in: repo)
        let moduleCheck = LoomPortableCommandLine.run(["loomc", "check", "packages/Demo/Sources/Demo/Loom/helpers.loom", "--json"], currentDirectory: repo)
        XCTAssertEqual(moduleCheck.exitCode, 0, moduleCheck.stdout + moduleCheck.stderr)
        let modulePayload = try parseJSON(moduleCheck.stdout)
        XCTAssertEqual(modulePayload["checked"] as? Int, 1)
        XCTAssertEqual(modulePayload["nodes"] as? Int, 0)

        _ = try write("Host/en.lproj/Localizable.strings", #""Demo.Title" = "Catalog Heading";"#, in: repo)
        _ = try write("packages/Demo/Sources/Demo/Loom/catalog.loom", "VStack { Text(l10n(\"Demo.Title\")); Text(l10n(\"Demo.Missing\")) }\n", in: repo)
        let host = LoomHostProfile.engine.with(tooling: LoomHostTooling(localizationDirectory: "Host", stringsPath: "Host/en.lproj/Localizable.strings", hostSourceDirectories: []))
        let l10nCheck = LoomPortableCommandLine.run(["loomc", "check", "catalog", "--repo", repo.path, "--json"], host: host, currentDirectory: repo)
        XCTAssertEqual(l10nCheck.exitCode, 1)
        let payload = try parseJSON(l10nCheck.stdout)
        let issues = try XCTUnwrap(payload["issues"] as? [[String: Any]])
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0]["message"] as? String, "unknown localization key Demo.Missing")
        XCTAssertEqual(issues[0]["line"] as? Int, 1)
    }

    func testCheckOfAFolderReadsAllItsFoldersExceptHiddenAndForeignOnes() throws {
        let folder = try makeDirectory()
        let own = ["a/one.loom", "m/deep/two.loom", "z/three.loom"]
        for name in own + [".build/copy.loom", "a/._one.loom", "m/node_modules/foreign.loom", "node_modules/foreign.loom", "submodules/foreign.loom"] {
            _ = try write(name, "Text(\"screen\")\n", in: folder)
        }
        #if os(Windows)
        var hidden = try write("a/hidden.loom", "Text(\"screen\")\n", in: folder), attributes = URLResourceValues()
        attributes.isHidden = true
        try hidden.setResourceValues(attributes)
        let link = Process()
        link.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? "C:/Windows/System32/cmd.exe")
        link.arguments = ["/c", "mklink", "/J", "up", ".."]
        link.currentDirectoryURL = folder.appendingPathComponent("a")
        link.standardOutput = FileHandle.nullDevice
        try link.run()
        link.waitUntilExit()
        XCTAssertEqual(link.terminationStatus, 0)
        #endif
        let files = try LoomPortableCheck.checkFiles(folder, root: nil, currentDirectory: folder)
        XCTAssertEqual(files.map { $0.pathComponents.drop { $0 != folder.lastPathComponent }.dropFirst().joined(separator: "/") }, own)

        _ = try write("a/broken.loom", "VStack { Text( }\n", in: folder)
        let result = LoomPortableCommandLine.run(["loomc", "check", folder.path], currentDirectory: folder)
        XCTAssertEqual(result.exitCode, 1, result.stdout + result.stderr)
        XCTAssertTrue(result.stdout.hasPrefix("Checked 3/4 files, 1 errors"), result.stdout)
    }

    func testCheckRejectsBadArgumentsAndUnknownOptions() throws {
        let folder = try makeDirectory()
        let unknown = LoomPortableCommandLine.run(["loomc", "check", "--bogus"], currentDirectory: folder)
        XCTAssertEqual(unknown.exitCode, 1)
        XCTAssertTrue(unknown.stderr.contains("unknown option --bogus"))

        let tooMany = LoomPortableCommandLine.run(["loomc", "check", "a.loom", "b.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(tooMany.exitCode, 1)
        let payload = try parseJSON(tooMany.stdout)
        XCTAssertEqual(payload["ok"] as? Bool, false)
        XCTAssertTrue((payload["error"] as? String)?.contains("wrong number of arguments") == true)

        let missing = LoomPortableCommandLine.run(["loomc", "check", "nope.loom"], currentDirectory: folder)
        XCTAssertEqual(missing.exitCode, 1)
        XCTAssertTrue(missing.stderr.contains("screen or path not found"))
    }

    func testCheckReportsUnsizedPictureAndAcceptsSizedOne() throws {
        let folder = try makeDirectory()
        _ = try write("bad.loom", "VStack {\n    Image(\"photo:1\")\n}\n", in: folder)
        _ = try write("good.loom", "VStack {\n    Image(\"photo:1\").frame(width: 120, height: 90)\n}\n", in: folder)

        let bad = LoomPortableCommandLine.run(["loomc", "check", "bad.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(bad.exitCode, 0, bad.stdout + bad.stderr)
        let badPayload = try parseJSON(bad.stdout)
        let badIssues = try XCTUnwrap(badPayload["issues"] as? [[String: Any]])
        XCTAssertEqual(badIssues.count, 1)
        XCTAssertEqual(badIssues[0]["severity"] as? String, "warning")
        XCTAssertEqual(badIssues[0]["line"] as? Int, 2)
        XCTAssertTrue((badIssues[0]["message"] as? String)?.hasPrefix("a picture without a size or a placeholder") == true)

        let good = LoomPortableCommandLine.run(["loomc", "check", "good.loom", "--json"], currentDirectory: folder)
        XCTAssertEqual(good.exitCode, 0, good.stdout + good.stderr)
        let goodPayload = try parseJSON(good.stdout)
        let goodIssues = try XCTUnwrap(goodPayload["issues"] as? [[String: Any]])
        XCTAssertTrue(goodIssues.isEmpty, "\(goodIssues)")
    }
}
