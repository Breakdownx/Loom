import AppKit
import LoomCore

extension LoomCoreTextBackend.Label.SpanText {
    public init(markdownLinks text: String, body: (font: LoomFont, color: CGColor), link: (font: LoomFont, color: CGColor),
                alignment: NSTextAlignment? = nil, substitute: (String) -> String = { $0 }, linkValue: (String) -> Any? = { _ in nil }) {
        self.init(markdownLinks: text, substitute: substitute, linkValue: linkValue) { run, isLink in
            let style = isLink ? link : body
            var span = LoomCoreTextBackend.Label.Span(run, font: style.font, color: style.color)
            span.alignment = alignment
            return span
        }
    }
}
