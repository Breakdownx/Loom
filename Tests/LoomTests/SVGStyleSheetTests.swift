import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class SVGStyleSheetTests: XCTestCase {
    private let red = VectorPaint.color(0xff00_00ff)
    private let blue = VectorPaint.color(0x0000_ffff)
    private let black = VectorPaint.color(0x0000_00ff)

    private func compile(_ css: String, _ body: String, limits: VectorLimits = .app) throws -> (nodes: [VectorNode], warnings: [String]) {
        let (vector, warnings) = try LoomSVG.compile("<svg viewBox='0 0 10 10'><style>\(css)</style>\(body)</svg>", limits: limits)
        return (vector.content.nodes, warnings)
    }

    private func fill(_ css: String, _ attributes: String = "class='a' id='i'", file: StaticString = #filePath, line: UInt = #line) throws -> VectorPaint {
        let nodes = try compile(css, "<g id='g' class='outer'><rect width='4' height='4' \(attributes)/></g>").nodes
        XCTAssertEqual(nodes.count, 1, file: file, line: line)
        return try XCTUnwrap(nodes.first, file: file, line: line).fill
    }

    func testIllustratorExport() throws {
        let (vector, warnings) = try LoomSVG.compile("""
        <?xml version="1.0" encoding="utf-8"?>
        <svg version="1.1" id="Layer_1" xmlns="http://www.w3.org/2000/svg" x="0px" y="0px" viewBox="0 0 24 24">
        <style type="text/css">
            .st0{fill:#F15A24;}
            .st1{fill:none;stroke:#0071BC;stroke-width:2;stroke-linecap:round;stroke-miterlimit:10;}
            .st2{fill:url(#SVGID_1_);}
        </style>
        <path class="st0" d="M0 0h8v8z"/>
        <path class="st1" d="M2 2L20 20"/>
        <linearGradient id="SVGID_1_"><stop offset="0" style="stop-color:#FFF"/><stop offset="1" style="stop-color:#000"/></linearGradient>
        <circle class="st2" cx="12" cy="12" r="4"/>
        </svg>
        """)
        let nodes = vector.content.nodes
        XCTAssertEqual(warnings, [])
        XCTAssertEqual(nodes.count, 3)
        XCTAssertEqual(nodes[0].fill, .color(0xf15a_24ff))
        XCTAssertEqual(nodes[1].fill, .none)
        XCTAssertEqual(nodes[1].stroke, .color(0x0071_bcff))
        XCTAssertEqual(nodes[1].strokeWidth, 2)
        XCTAssertEqual(nodes[1].cap, 1)
        XCTAssertEqual(nodes[1].miter, 10)
        XCTAssertEqual(vector.content.gradients.count, 1)
        XCTAssertNil(vector.content.validate(.app))
    }

    func testFigmaAndInkscapeStyleBlocksInCDATA() throws {
        let result = try compile("<![CDATA[ <!-- .a > rect { fill: red } --> /* } */ .b, .c { fill: blue } ]]>",
                                 "<g class='a'><rect width='1' height='1'/></g><rect class='x c' width='1' height='1'/>")
        XCTAssertEqual(result.nodes.map(\.fill), [red, blue])
        XCTAssertEqual(result.warnings, [])
    }

    func testSelectors() throws {
        for selector in ["rect", "*", ".a", "#i", "rect.a", "rect#i.a", "[width]", "[width='4']", "[width=\"4\"]", "[class=a]", "g rect", "g > rect", "g>rect",
                         "#g .a", ".outer > .a", ":root rect", "svg:root > g > rect", "svg rect", "ellipse, rect", "* > * > rect", "svg g > .a"] {
            XCTAssertEqual(try fill("\(selector) { fill: red }"), red, selector)
        }
        for selector in ["[data-label='a]b']", "[data-label=\"a]b\"]"] {
            XCTAssertEqual(try fill("\(selector) { fill: red }", "class='a' id='i' data-label='a]b'"), red, selector)
        }
        for selector in ["Rect", ".b", ".A", "#a", "rect.b", "[height='5']", "[rx]", "svg > rect", "rect g", "rect:root", "circle rect", ".a .a", "g > g > rect"] {
            XCTAssertEqual(try fill("\(selector) { fill: red }"), black, selector)
        }
    }

    func testADescendantSearchTriesEveryAncestor() throws {
        let nodes = try compile(".x > .y rect { fill: red }", "<g class='x'><g class='y'><g class='y'><rect width='1' height='1'/></g></g></g>").nodes
        XCTAssertEqual(nodes.map(\.fill), [red])
    }

    func testCascade() throws {
        XCTAssertEqual(try fill(".a { fill: blue } .a { fill: red }"), red)
        XCTAssertEqual(try fill("#i { fill: red } g rect.a { fill: blue }"), red)
        XCTAssertEqual(try fill(".a { fill: red } g g rect, g rect { fill: blue }"), red)
        XCTAssertEqual(try fill(".a { fill: red }", "class='a' fill='blue'"), red)
        XCTAssertEqual(try fill(".a { fill: blue }", "class='a' style='fill: red'"), red)
        XCTAssertEqual(try fill(".a { fill: red !important } #i { fill: blue }"), red)
        XCTAssertEqual(try fill(".a { fill: red ! IMPORTANT }", "class='a' style='fill: blue'"), red)
        XCTAssertEqual(try fill(".a { fill: blue !important }", "class='a' style='fill: red !important'"), red)
        XCTAssertEqual(try fill(".a { fill: blue !important }", "class='a' style='fill: red ! IMPORTANT'"), red)
        XCTAssertEqual(try fill("g { fill: red }"), red)
        XCTAssertEqual(try fill("g { fill: blue } * { fill: red }"), red)
        XCTAssertEqual(try fill("rect { fill: blue; fill: red }"), red)
    }

    func testRepeatedInlineDeclarationsRespectPriorityThenOrder() throws {
        XCTAssertEqual(try fill("", "style='fill: red !important; fill: blue'"), red)
        XCTAssertEqual(try fill(".a { fill: blue !important }", "class='a' style='FILL: red ! IMPORTANT; fill: blue'"), red)
        XCTAssertEqual(try fill("", "style='fill: red; fill: blue !important'"), blue)
        XCTAssertEqual(try fill("", "style='fill: red !important; fill: blue !important'"), blue)
        XCTAssertEqual(try fill("", "style='stroke: red !important; fill: red; fill: blue'"), blue)
    }

    func testSelectorsReadTheDocumentBeforeAnyRuleIsApplied() throws {
        XCTAssertEqual(try fill("g { fill: blue } [fill] > rect { fill: red }", ""), blue)
    }

    func testRulesReachStopsClipsAndUsedShapes() throws {
        let (vector, warnings) = try LoomSVG.compile("""
        <svg viewBox="0 0 10 10">
          <style>.s { stop-color: red; stop-opacity: .5 } .k { clip-rule: evenodd } .u { fill: blue } .c { clip-path: url(#clip) } .h { display: none }</style>
          <defs>
            <linearGradient id="g"><stop class="s"/><stop offset="1"/></linearGradient>
            <clipPath id="clip"><path class="k" d="M0 0h9v9H0z"/></clipPath>
            <rect id="r" class="u" width="2" height="2"/>
          </defs>
          <rect class="c" width="4" height="4" fill="url(#g)"/>
          <use href="#r"/>
          <rect class="h" width="1" height="1"/>
        </svg>
        """)
        XCTAssertEqual(warnings, [])
        XCTAssertEqual(vector.content.nodes.filter { !$0.group }.count, 2)
        XCTAssertEqual(vector.content.clips.count, 1)
        XCTAssertEqual(vector.content.gradients.count, 1)
        XCTAssertEqual(vector.content.nodes.last?.fill, blue)
    }

    func testMediaAndTypeOfASheet() throws {
        XCTAssertEqual(try fill("@media screen { .a { fill: red } }"), red)
        XCTAssertEqual(try fill("@media print, all { @media screen { .a { fill: red } } }"), red)
        XCTAssertEqual(try fill("@media print { .a { fill: red } }"), black)
        let dark = try compile("@media (prefers-color-scheme: dark) { rect { fill: red } } rect { stroke: blue }", "<rect width='1' height='1'/>")
        XCTAssertEqual(dark.nodes.map(\.fill), [black])
        XCTAssertEqual(dark.nodes.map(\.stroke), [blue])
        XCTAssertEqual(dark.warnings, ["media conditions in style sheets are ignored with their rules"])
        let less = try LoomSVG.compile("<svg><style type='text/less'>rect { fill: red }</style><rect width='1' height='1'/></svg>")
        XCTAssertEqual(less.vector.content.nodes.map(\.fill), [black])
        XCTAssertEqual(less.warnings, ["style sheets of type text/less are ignored"])
    }

    func testUnsupportedPartsWarnAndKeepTheRest() throws {
        let cases: [(String, String)] = [
            ("@import url('a;b.css'); .a { fill: red }", "external references are ignored"),
            (".a:hover, .a { fill: red }", "the style selector .a:hover is not supported and is ignored"),
            (".b + .a { fill: blue } .a { fill: red }", "the style selector .b + .a is not supported and is ignored"),
            ("@keyframes k { from { fill: blue } to { fill: blue } } .a { fill: red }", "SVG animations are ignored; animate with Loom modifiers"),
            ("@layer x { .a { fill: blue } } .a { fill: red }", "@layer rules in style sheets are ignored"),
            (".a { transform: rotate(4deg); fill: red }", "transform in style sheets is ignored; use the transform attribute"),
        ]
        for (css, warning) in cases {
            let result = try compile(css, "<rect class='a' width='1' height='1'/>")
            XCTAssertEqual(result.nodes.map(\.fill), [red], css)
            XCTAssertEqual(result.warnings, [warning], css)
        }
    }

    func testGeometryAndReferencesCannotBeChanged() throws {
        let nodes = try compile("rect { width: 9; d: path('M0 0'); href: url(#x); id: y; fill: red }", "<rect width='1' height='1'/>").nodes
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes.first?.fill, red)
    }

    func testMalformedSheetsDoNotFail() throws {
        for css in ["", "}", "{", "{}", "rect", "rect {", "rect { fill", "rect { fill: }", "rect { : red }", "/*", "rect { fill: 'red }", ", { fill: red }", "[ { fill: red }",
                    "[width { fill: red }", "rect > { fill: red }", "> rect { fill: red }", "rect >> rect { fill: red }", ". { fill: red }", ".1 { fill: red }", "@", "@media", "@media {",
                    "rect { a { fill: red } }"] {
            XCTAssertEqual(try compile(css, "<rect width='1' height='1'/>").nodes.map(\.fill), [black], css)
        }
        XCTAssertEqual(try fill("rect { fill: red"), red)
        XCTAssertEqual(try fill("} ; rect { fill: red }"), black)
        XCTAssertEqual(try fill("circle { fill: blue } } rect { fill: red }"), black)
        XCTAssertEqual(try fill("rect { fill: red; fill: nonsense(1) }"), red)
    }

    func testMatchingWorkIsBounded() throws {
        let rules = String(repeating: "* * { fill: red } ", count: 200)
        let body = String(repeating: "<rect width='1' height='1'/>", count: 1_500)
        XCTAssertThrowsError(try compile(rules, body, limits: .untrusted)) {
            XCTAssertEqual(($0 as? SVGError)?.message, "style sheets need more than 128000 matching steps")
        }
        XCTAssertEqual(try compile(rules, body).nodes.count, 1_500)
    }

    func testIndexedStyleSheetMatchesLinearEvaluationOnGeneratedSVGs() throws {
        let limits = VectorLimits.app
        let colors = ["#112233", "#445566", "#778899", "#aa3344", "#229955", "#cc7711"]
        for seed in 0 ..< 24 {
            var css = ":root { fill: \(colors[seed % colors.count]); } "
            css += "* { stroke-width: \(1 + seed % 3); } "
            css += "rect { fill: \(colors[(seed + 1) % colors.count]); } "
            css += "path[d] { stroke: \(colors[(seed + 2) % colors.count]); } "
            css += "path[d='M0 0L4 4'] { fill-opacity: 0.75; } "
            css += ".c\(seed % 4) { fill: \(colors[(seed + 3) % colors.count]); fill: \(colors[(seed + 4) % colors.count]); } "
            css += ".g\(seed % 3) > .c\((seed + 1) % 4) { stroke: \(colors[(seed + 5) % colors.count]) !important; opacity: 0.8; } "
            css += ".g\(seed % 3) #n\(seed % 5) { fill: \(colors[(seed + 2) % colors.count]) !important; } "
            css += "#n\((seed + 1) % 5) { stroke-opacity: 0.5; } "
            var body = ""
            for k in 0 ..< 8 {
                let grp = "g\((seed + k) % 3)"
                let cls = k % 3 == 0 ? "c\(k % 4)" : (k % 3 == 1 ? "c\(k % 4) c\((k + 1) % 4) c\(k % 4)" : "")
                let idAttr = k < 5 ? " id='n\(k)'" : ""
                let clsAttr = cls.isEmpty ? "" : " class='\(cls)'"
                let inlineAttr = k % 2 == 0 ? " style='stroke: #010203; opacity: 0.9 \(k % 4 == 0 ? "!important" : "")'" : ""
                if k % 2 == 0 {
                    body += "<g class='\(grp)'><rect\(idAttr)\(clsAttr)\(inlineAttr) x='\(k)' y='0' width='3' height='3' rx='2'/></g>"
                } else {
                    let d = k == 1 ? "M0 0L4 4" : "M\(k) 0 L\(k + 2) 4 Z"
                    body += "<g class='\(grp)'><path\(idAttr)\(clsAttr)\(inlineAttr) d='\(d)'/></g>"
                }
            }
            let svg = "<svg viewBox='0 0 24 24'><style>\(css)</style>\(body)</svg>"
            let bytes = Array(svg.utf8)

            func run(indexed: Bool) throws -> (UInt64, [UInt8], [String]) {
                var reader = XMLReader(bytes: bytes, maxElements: limits.maxNodes * 4 + 64, maxDepth: limits.maxDepth + 16, maxBytes: limits.maxSourceBytes)
                let root = try reader.parse()
                var sheet = SVGStyleSheet(maximumSteps: limits.maxNodes * 64)
                func collectStyles(_ e: XMLElement) {
                    if e.name == "style" { sheet.add(e) }
                    for child in e.children { collectStyles(child) }
                }
                collectStyles(root)
                try sheet.apply(to: root, sourceBytes: bytes, indexed: indexed)
                var builder = SVGBuilder(limits: limits, sourceBytes: bytes)
                for message in sheet.warnings { builder.warn(message) }
                try builder.build(root, hasIDs: reader.hasID, hasStyles: false)
                let vector = LoomVector(builder.c)
                return (vector.digest, vector.encoded(), builder.warnings)
            }

            let fast = try run(indexed: true)
            let plain = try run(indexed: false)
            XCTAssertEqual(fast.0, plain.0, "digest mismatch for seed \(seed)")
            XCTAssertEqual(fast.1, plain.1, "encoded bytes mismatch for seed \(seed)")
            XCTAssertEqual(fast.2, plain.2, "warnings mismatch for seed \(seed)")
        }
    }
}
