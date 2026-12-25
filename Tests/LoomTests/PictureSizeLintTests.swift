import LoomCore
import XCTest
@testable import LoomCompiler

final class PictureSizeLintTests: XCTestCase {
    private let declarations = """
    state photo = "photo:1"
    state avatar = "avatar:1"
    state rows = []
    state loading = false
    component PhotoCard(name) { VStack { Image(name).contentMode("fill") } }

    """

    private func found(_ view: String) throws -> [CompileError] {
        var warnings: [CompileError] = []
        _ = try LoomCompiler.compile(declarations + view, performanceChecks: true, warnings: { warnings.append($0) })
        return warnings.filter { $0.message.contains("without a") && $0.message.contains("or a placeholder:") }
    }

    func testUnsizedHostPicturesAreReported() throws {
        let cases = [
            ("Image(\"photo\")", "a picture without a size or a placeholder"),
            ("Image(\"photo:42\")", "a picture without a size or a placeholder"),
            ("Image(\"avatar:me\")", "a picture without a size or a placeholder"),
            ("Image(\"https://example.com/a.jpg\")", "a picture without a size or a placeholder"),
            ("Image(\"cover.webp\")", "a picture without a size or a placeholder"),
            ("Image(photo)", "a picture without a size or a placeholder"),
            ("Image(avatar)", "a picture without a size or a placeholder"),
            ("ScrollView { List { for row in rows key row.id { Image(row.photo) } } }", "a picture without a size or a placeholder"),
            ("ScrollView { List { for row in rows key row.id { Image(\"photo:\" + str(row.id)) } } }", "a picture without a size or a placeholder"),
            ("ScrollView { List { for row in rows key row.id { Image(row.image).crossfade(0.2, hosted: true) } } }", "a picture without a size or a placeholder"),
            ("ScrollView { List { for row in rows key row.id { Image(row.image).crossfade(loading ? 0.1 : 0.2, hosted: true) } } }", "a picture without a size or a placeholder"),
            ("Image(loading ? \"photo:1\" : \"photo:2\")", "a picture without a size or a placeholder"),
            ("ScrollView { List { for row in rows key row.id { Image(row.image).contentMode(\"fill\") } } }", "a picture without a size or a placeholder"),
            ("Image(\"photo\").aspect(16 / 9)", "a picture without a size or a placeholder"),
            ("Image(\"photo\").frame(width: 120)", "a picture without a height or a placeholder"),
            ("Image(\"photo\").fillWidth()", "a picture without a height or a placeholder"),
            ("Image(\"photo\").frame(height: 90)", "a picture without a width or a placeholder"),
            ("Image(\"photo\").fillHeight()", "a picture without a width or a placeholder"),
            ("PhotoCard(name: photo)", "a picture without a size or a placeholder"),
        ]
        for (view, prefix) in cases {
            let warnings = try found("VStack {\n\(view)\n}")
            XCTAssertEqual(warnings.count, 1, view)
            XCTAssertEqual(warnings.first?.message.hasPrefix(prefix), true, view)
            XCTAssertEqual(warnings.first?.strict, false, view)
            XCTAssertNil(warnings.first?.file, view)
        }
    }

    func testSizedOrBackedPicturesAreNotReported() throws {
        let cases = [
            "Image(\"photo\").frame(width: 120, height: 90)",
            "Image(photo).frame(width: 120, height: 90)",
            "Image(photo).fillWidth().fillHeight()",
            "Image(photo).fillWidth().aspect(16 / 9)",
            "Image(photo).frame(width: 120).aspect(1.5)",
            "Image(photo).frame(height: 90).aspect(1)",
            "HStack { Image(photo).grow().frame(height: 90) }",
            "VStack { Image(photo).grow().frame(width: 120) }",
            "ZStack { Image(\"photo\") }.frame(width: 120, height: 90)",
            "ZStack { Rect().fill(.surface).frame(width: 120, height: 90); Image(\"photo\") }",
            "ZStack { Circle().fill(.surface).frame(width: 40, height: 40); Image(avatar) }",
            "ZStack { if loading { Rect().fill(.surface).frame(width: 120, height: 90) }; Image(photo) }",
            "VStack { Image(\"photo\") }.frame(width: 120, height: 90)",
            "Image(photo).holdsFirst()",
            "Image(photo).hidden(true)",
            "Image(photo).opacity(0)",
        ]
        for view in cases {
            XCTAssertEqual(try found("VStack {\n\(view)\n}").map(\.message), [], view)
        }
    }

    func testIconsAndSymbolsAreNotReported() throws {
        let cases = [
            "Image(\"\")",
            "Image(\"xmark\")",
            "Image(\"chevron.right\").color(.secondary)",
            "Image(\"speaker.fill\").symbol(size: 16, weight: .semibold)",
            "Image(\"arrow.up\").foreground(.accent)",
            "Image(\"theme:Icon_Register_AddPhoto:accentText\")",
            "Image(\"icon.chatListMuted\")",
            "Image(\"next\").flipsForRightToLeft()",
            "Image(photo).tint(.accent)",
            "Image(photo).color(.secondary)",
            "Image(photo).symbol(size: 18)",
            "Image(photo).checkmark(\"selected\")",
            "Image(\"card\").contentMode(\"slice 8 8 8 8\")",
            "ScrollView { List { for row in rows key row.id { Image(row.icon) } } }",
            "ScrollView { List { for row in rows key row.id { Image(row.photoBadge) } } }",
            "ScrollView { List { for row in rows key row.id { Image(\"theme:\" + row.name) } } }",
        ]
        for view in cases {
            XCTAssertEqual(try found("VStack {\n\(view)\n}").map(\.message), [], view)
        }
    }

    func testTheWarningNamesTheFileOfAModule() throws {
        var warnings: [CompileError] = []
        _ = try LoomCompiler.compile("""
        import "./card.loom"
        state photo = "photo:1"
        VStack { Card(photo: photo) }
        """, modules: { _, _ in
            LoomModuleSource(id: "/modules/card.loom", text: "component Card(photo) {\n    Image(photo)\n}")
        }, performanceChecks: true, warnings: { warnings.append($0) })
        let matched = warnings.filter { $0.message.contains("or a placeholder:") }
        XCTAssertEqual(matched.map(\.file), ["/modules/card.loom"])
        XCTAssertEqual(matched.map(\.line), [2])
    }

    func testAPreludeComponentIsReportedWhereTheViewUsesIt() throws {
        var warnings: [CompileError] = []
        _ = try LoomCompiler.compile("""
        state photo = "photo:1"
        VStack {
            Picture(name: photo)
        }
        """, prelude: "component Picture(name) { Image(name) }", performanceChecks: true, warnings: { warnings.append($0) })
        let matched = warnings.filter { $0.message.contains("or a placeholder:") }
        XCTAssertEqual(matched.map(\.line), [3])
        XCTAssertEqual(matched.map(\.column), [5])
        XCTAssertEqual(matched.first?.message.hasPrefix("Picture has a picture without a size or a placeholder"), true)
        XCTAssertNil(matched.first?.file)
    }

    func testOrdinaryCompileSkipsPictureSizeCheck() throws {
        let bad = declarations + "VStack { Image(\"photo\") }"
        let ordinary = try LoomCompiler.compile(bad)
        var defaultWarnings: [CompileError] = []
        let withDefaultWarnings = try LoomCompiler.compile(bad, warnings: { defaultWarnings.append($0) })
        var checkedWarnings: [CompileError] = []
        let checked = try LoomCompiler.compile(bad, performanceChecks: true, warnings: { checkedWarnings.append($0) })
        XCTAssertEqual(ordinary.encoded(), checked.encoded())
        XCTAssertEqual(withDefaultWarnings.encoded(), checked.encoded())
        XCTAssertEqual(defaultWarnings.filter { $0.message.contains("or a placeholder:") }.count, 0)
        XCTAssertEqual(checkedWarnings.filter { $0.message.contains("or a placeholder:") }.count, 1)
    }
}
