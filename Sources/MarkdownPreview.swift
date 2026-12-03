import SwiftUI

// Prepared only on entering Preview / changing the saved source, never while scrolling.
struct MarkdownBlock: Identifiable {
    enum Kind { case paragraph, heading(Int), bullet, quote, code }
    let id: Int
    let kind: Kind
    let text: String
    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = [], paragraph: [String] = [], code: [String] = []
        var inCode = false
        func append(_ kind: Kind, _ text: String) { blocks.append(.init(id: blocks.count, kind: kind, text: text)) }
        func flush() { if !paragraph.isEmpty { append(.paragraph, paragraph.joined(separator: "\n")); paragraph = [] } }
        for line in source.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                if inCode { append(.code, code.joined(separator: "\n")); code = [] } else { flush() }
                inCode.toggle(); continue
            }
            if inCode { code.append(line); continue }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); continue }
            let level = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), line.dropFirst(level).hasPrefix(" ") {
                flush(); append(.heading(level), String(line.dropFirst(level + 1)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush(); append(.bullet, String(line.dropFirst(2)))
            } else if line.hasPrefix("> ") {
                flush(); append(.quote, String(line.dropFirst(2)))
            } else { paragraph.append(line) }
        }
        flush()
        if inCode { append(.code, code.joined(separator: "\n")) }
        return blocks
    }
}
struct MarkdownPreview: View {
    let source: String
    @State private var blocks: [MarkdownBlock] = []
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(blocks) { block in
                    switch block.kind {
                    case .heading(let level): Text(.init(block.text)).font(level == 1 ? .title : level == 2 ? .title2 : .headline).bold()
                    case .bullet: HStack(alignment: .top) { Text("•"); Text(.init(block.text)) }
                    case .quote: Text(.init(block.text)).foregroundStyle(.secondary).padding(.leading, 12)
                    case .code: Text(block.text).font(.system(.body, design: .monospaced)).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    case .paragraph: Text(.init(block.text))
                    }
                }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .task(id: source) { blocks = MarkdownBlock.parse(source) }
    }
}
