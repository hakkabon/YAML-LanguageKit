import Foundation
import Grammar
import IncrementalParsing
import LanguageTooling
import Lexer
import LL_Parsing
import Parser

/// A deliberately named metadata profile, not a claim of complete YAML support.
/// Front-matter envelope recognition and rendering belong to the host language.
public struct YAMLMetadataProvider: LanguageToolingProvider {
    public init() {}
    public let descriptor = LanguageProviderDescriptor(id: "yaml-metadata", displayName: "YAML Metadata",
        fileExtensions: [], distribution: .externalLanguageKit,
        capabilities: [.syntaxHighlighting, .incrementalAnalysis, .diagnostics, .recovery])
    public func makeToolingSession() -> any LanguageToolingSession { YAMLMetadataSession() }

    public static func recoveryReplacement(for action: LanguageProviderRecoveryAction) -> String? {
        guard case .insert(let literal, _) = action, ["]", "}", "\"", "'", "\\\""].contains(literal) else { return nil }
        return literal
    }
}

/// All token matching, restart/convergence, predictive parsing, region reuse and
/// delimiter recovery use the existing ecosystem implementations. This session
/// only projects their output and marks syntax outside the metadata profile.
public actor YAMLMetadataSession: LanguageToolingSession {
    private let parser: LLParser
    private var lexer: GrammarIncrementalTokenizer
    private var parseSession = LLParseSession()
    private let terminals: [String: Terminal]
    private let boundaries: [LLRecoveryBoundary]

    public init() {
        do {
            // SwiftPM builds use a command-line resource layout. Installed Apple apps
            // carry package bundles in their resource directory instead.
            let packaged = Bundle.main.resourceURL?.appendingPathComponent("YAML-LanguageKit_YAMLMetadata.bundle")
            let resources = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
            let url = resources.url(forResource: "YAMLMetadata", withExtension: "grammar")!
            let source = try String(contentsOf: url, encoding: .utf8)
            let reader = GrammarParser(grammar: source, reportsDiagnostics: false)
            let syntax = reader.parse()
            guard reader.diagnostics.isEmpty else { throw ProfileError.invalidGrammar }
            let lowered = StandardNotation().rewriteToStandardNotation(syntax: syntax)
            let grammar = Grammar(productions: lowered.0, start: .init(name: lowered.start), lexicalTokens: lowered.lexical)
            parser = LLParser(grammar: grammar)
            terminals = grammar.lexicalTokens
            boundaries = [.init(scope: .init(name: "List"), opening: terminals["LBRACKET"]!, closing: terminals["RBRACKET"]!,
                synchronization: [terminals["NEWLINE"]!, .meta(.eof)], discardUnmatchedClosing: true),
                .init(scope: .init(name: "FlowMap"), opening: terminals["LBRACE"]!, closing: terminals["RBRACE"]!,
                    synchronization: [terminals["NEWLINE"]!, .meta(.eof)], discardUnmatchedClosing: true)]
            lexer = RestartAndConvergeTokenizer(scanner: try GrammarDrivenLexer(
                specification: reader.lexicalSpecification, restartPolicy: .lineStart))
        } catch { preconditionFailure("Invalid YAML metadata grammar: \(error)") }
    }

    public func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws -> LanguageProviderAnalysis {
        if let change, change.after != snapshot { throw LanguageProviderError.inconsistentChange }
        let lexed = lexer.tokenize(snapshot: snapshot, change: change)
        let profile = YAMLMetadataProfile(source: snapshot.text, tokens: lexed.output.tokens)
        var diagnostics = profile.notices
        var edits: [LanguageProviderRecoveryEdit] = []
        var tokens: [YAMLPositionedToken] = []
        for token in lexed.output.tokens {
            if profile.excludes(token.range) { continue }
            var kind = token.kind
            if kind == "OPEN_DOUBLE" || kind == "OPEN_SINGLE" {
                let single = kind == "OPEN_SINGLE"
                var insertion = single ? "'" : "\""
                if !single && token.lexeme.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 {
                    insertion = "\\" + insertion
                }
                let id = "yaml.quote.\(token.range.lowerBound)"
                diagnostics.append(.init(id: id, severity: .warning, message: "Close the metadata string on this line",
                    range: .init(location: token.range.upperBound, length: 0), expected: [insertion]))
                edits.append(.init(action: .insert(terminal: insertion, atUTF16Offset: token.range.upperBound), diagnosticID: id))
                kind = single ? "SINGLE" : "DOUBLE"
            }
            tokens.append(.init(kind: kind, range: token.range, eof: token.isEndOfInput))
        }
        // Grammar rows end at a logical newline, including a last row at EOF.
        if tokens.count > 1 && tokens[tokens.count - 2].kind != "NEWLINE" {
            tokens.insert(.init(kind: "NEWLINE", range: snapshot.utf16Count..<snapshot.utf16Count, eof: false), at: tokens.count - 1)
        }
        let stream = YAMLTokenStream(source: snapshot.text, tokens: tokens, terminals: terminals)
        let parsed = parseSession.parse(parser: parser, stream: stream, boundaries: boundaries)
        let syntaxIssues = parsed.diagnostics.enumerated().map { index, issue in
            let range = issue.range.map { NSRange($0, in: snapshot.text) } ?? NSRange(location: snapshot.utf16Count, length: 0)
            let expected = issue.expected.map { terminal in
                self.terminals.first(where: { $0.value == terminal })?.key ?? terminal.description
            }
            return LanguageProviderDiagnostic(id: "yaml.syntax.\(index)", severity: .warning,
                message: "Expected " + expected.joined(separator: ", ") + " in YAML metadata",
                range: .init(location: range.location, length: range.length), expected: expected)
        }
        diagnostics += syntaxIssues
        for repair in parsed.recoveryEdits {
            // Only offer a literal list closer, linked to its parser diagnostic.
            // Missing category tokens (KEY/value) are never inserted as words.
            guard case .insert(let terminal, let at) = repair, [terminals["RBRACKET"], terminals["RBRACE"]].contains(terminal),
                  tokens.indices.contains(at) else { continue }
            let offset = tokens[at].range.lowerBound
            let issueIndex = parsed.diagnostics.indices.first { index in
                syntaxIssues[index].range.location == offset && parsed.diagnostics[index].expected.contains(terminal)
            }
            if let issueIndex {
                let literal = terminal == terminals["RBRACKET"] ? "]" : "}"
                edits.append(.init(action: .insert(terminal: literal, atUTF16Offset: offset), diagnosticID: syntaxIssues[issueIndex].id))
            }
        }
        diagnostics += lexed.output.diagnostics.filter { !profile.excludes($0.range) }.map {
            .init(id: "yaml.lex.\($0.range.lowerBound)", severity: .warning, message: $0.message,
                  range: .init($0.range.lowerBound, $0.range.upperBound))
        }
        let coloring = lexed.output.elements.compactMap { element -> LanguageProviderToken? in
            let classification: String
            switch element.kind {
            case .trivia("COMMENT"): classification = "comment"
            case .trivia: return nil
            case .invalid: classification = "invalid"
            case .token(let kind):
                switch kind {
                case "NEWLINE": return nil
                case "KEY", "TRUE", "FALSE", "NULL": classification = "keyword"
                case "NUMBER": classification = "number"
                case "PLAIN", "DOUBLE", "SINGLE", "OPEN_DOUBLE", "OPEN_SINGLE": classification = "string"
                default: classification = "operator"
                }
            }
            return .init(range: .init(element.range.lowerBound, element.range.upperBound), classification: classification)
        }
        return .init(languageID: "yaml-metadata", revision: snapshot.revision, tokens: coloring,
            diagnostics: diagnostics, recoveryEdits: edits, operations: [
                .init(operation: "lexing", evidence: .init(strategy: lexed.metrics.incremental ? .incremental : .full,
                    measurements: [.init(dimension: .tokens, reused: lexed.metrics.reusedPrefixTokenCount + lexed.metrics.reusedSuffixTokenCount,
                        rebuilt: lexed.metrics.generatedTokenCount, strategy: "restart-and-converge")])),
                .init(operation: "parsing", evidence: .init(strategy: parseSession.metrics.reusedRules > 0 ? .incremental : .full,
                    measurements: [.init(dimension: .init(rawValue: "predictiveRules"), reused: parseSession.metrics.reusedRules,
                        rebuilt: parseSession.metrics.rebuiltRules, strategy: "native-ll-rules")]))
            ])
    }
    private enum ProfileError: Error { case invalidGrammar }
}

struct YAMLPositionedToken {
    let kind: String
    let range: Range<Int>
    let eof: Bool
}
struct YAMLTokenStream: TokenStream {
    let source: String
    let tokens: [YAMLPositionedToken]
    let terminals: [String: Terminal]
    var count: Int { tokens.count }
    func terminal(at position: Int) -> (terminal: Terminal, range: Range<String.Index>) {
        let token = tokens[position]
        return (token.eof ? .meta(.eof) : (terminals[token.kind] ?? .string(string: token.kind)),
            String.Index(utf16Offset: token.range.lowerBound, in: source)..<String.Index(utf16Offset: token.range.upperBound, in: source))
    }
}
