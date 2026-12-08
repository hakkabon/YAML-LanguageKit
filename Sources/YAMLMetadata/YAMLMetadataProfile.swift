import Foundation
import IncrementalParsing
import Lexer

/// Profile admission is separate from syntax errors. Advanced YAML is retained
/// as source and explicitly reported as outside this initial profile. No parser
/// claims to validate an ignored subtree, and no speculative edits target it.
struct YAMLMetadataProfile {
    let ignored: [Range<Int>]
    let notices: [LanguageProviderDiagnostic]

    init(source: String, tokens: [GrammarLexicalToken]) {
        let text = source as NSString
        var ignored: [Range<Int>] = []
        var notices: [LanguageProviderDiagnostic] = []
        var start = 0
        var flowDepth = 0
        var tokenCursor = 0
        while start < text.length {
            var end = start
            while end < text.length && ![10, 13].contains(text.character(at: end)) { end += 1 }
            while tokenCursor < tokens.count && tokens[tokenCursor].range.lowerBound < start { tokenCursor += 1 }
            let lower = tokenCursor
            while tokenCursor < tokens.count && tokens[tokenCursor].range.lowerBound < end { tokenCursor += 1 }
            let lineTokens = tokens[lower..<tokenCursor].filter { !$0.isEndOfInput && $0.kind != "NEWLINE" }
            if let first = lineTokens.first {
                let indent = text.substring(with: NSRange(location: start, length: first.range.lowerBound - start))
                let advanced = lineTokens.contains { token in
                    token.kind == "PLAIN" && token.lexeme.first.map { "&*!|>%?".contains($0) } == true
                }
                let nested = !indent.isEmpty && flowDepth == 0
                let rootScalar = flowDepth == 0 && !["KEY", "DOUBLE", "SINGLE", "OPEN_DOUBLE", "OPEN_SINGLE"].contains(first.kind)
                if advanced || nested || rootScalar {
                    ignored.append(start..<end)
                    notices.append(.init(id: "yaml.profile.\(start)", severity: .information,
                        message: "Outside the YAML metadata profile: use top-level fields, scalar values and flow collections",
                        range: .init(start, end)))
                } else {
                    for token in lineTokens {
                        if ["LBRACKET", "LBRACE"].contains(token.kind) { flowDepth += 1 }
                        if ["RBRACKET", "RBRACE"].contains(token.kind) { flowDepth = max(0, flowDepth - 1) }
                    }
                }
            }
            if end < text.length {
                let cr = text.character(at: end) == 13
                end += 1
                if cr && end < text.length && text.character(at: end) == 10 { end += 1 }
            }
            start = end
        }
        self.ignored = ignored
        self.notices = notices
    }

    func excludes(_ range: Range<Int>) -> Bool {
        ignored.contains { $0.overlaps(range) }
    }
}
