import Foundation
import IncrementalParsing
import Testing
@testable import YAMLMetadata

struct YAMLMetadataTests {
    @Test func commonMetadataUsesTheGrammarPipeline() async throws {
        let source = "title: Hello, world\nauthor: O'Brien\ndate: 2026-12-09\ndraft: false\ntags: [Swift, parsing, [nested, list],]\nempty:\n# comment\n"
        let session = YAMLMetadataProvider().makeToolingSession()
        let result = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(result.diagnostics.isEmpty)
        #expect(result.tokens.contains { $0.classification == "comment" })
        #expect(result.operations.map(\.operation) == ["lexing", "parsing"])
    }
    @Test func quoteAndListRecoveryPreserveTheFollowingField() async throws {
        for source in ["title: \"open\nnext: yes\n", "tags: [one, two\nnext: yes\n"] {
            let result = try await YAMLMetadataProvider().makeToolingSession().analyze(.init(text: source, revision: .init(1)), change: nil)
            #expect(!result.diagnostics.isEmpty)
            #expect(!result.recoveryEdits.isEmpty)
            #expect(result.recoveryEdits.allSatisfy { $0.range.upperBound <= source.utf16.count })
            var fixed = source
            for repair in result.recoveryEdits.sorted(by: { $0.range.location > $1.range.location }) {
                if case .insert(let spelling, let offset) = repair.action {
                    fixed = (fixed as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: spelling)
                }
            }
            let checked = try await YAMLMetadataProvider().makeToolingSession().analyze(.init(text: fixed, revision: .init(2)), change: nil)
            #expect(checked.diagnostics.isEmpty)
            #expect(fixed.contains("next: yes"))
        }
    }
    @Test func unsupportedYAMLIsExplicitAndReceivesNoGuessedRepairs() async throws {
        let source = "author:\n  name: Uffe\nvalue: &anchor 1\nblock: |\n  more text\n"
        let result = try await YAMLMetadataProvider().makeToolingSession().analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(result.diagnostics.contains { $0.severity == .information })
        #expect(result.recoveryEdits.isEmpty)
    }
}

extension YAMLMetadataTests {
    @Test func flowCollectionsMaySpanLinesAndKeepHashesAndUnicodeInStrings() async throws {
        let source = "author: {name: Uffe, active: true}\ntags: [\n  swift, # note\n  grammar,\n]\nurl: https://example.test/#part\ntitle: A\u{00A0}B\u{2028}C\n"
        let result = try await YAMLMetadataProvider().makeToolingSession().analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(result.diagnostics.isEmpty)
    }
    @Test func scalarEditUsesNativeLexerAndParserReuse() async throws {
        let session = YAMLMetadataProvider().makeToolingSession()
        let before = SourceSnapshot(text: "title: Draft\ndraft: false\ntags: [swift, grammar]\ncount: 1\n", revision: .init(1))
        _ = try await session.analyze(before, change: nil)
        let offset = (before.text as NSString).range(of: "1").location
        let change = try SourceEdit(baseRevision: before.revision, range: .init(location: offset, length: 1), replacement: "2").applying(to: before)
        let result = try await session.analyze(change.after, change: change)
        #expect(result.evidence(for: "lexing")?.strategy == .incremental)
        #expect(result.evidence(for: "parsing")?.strategy == .incremental)
    }
    @Test func seededEditsMatchFreshAnalysisAndKeepAllRangesValid() async throws {
        let session = YAMLMetadataProvider().makeToolingSession()
        var snapshot = SourceSnapshot(text: "title: 😀 Draft\ntags: [swift, grammar]\ndraft: false\n", revision: .init(1))
        _ = try await session.analyze(snapshot, change: nil)
        var seed: UInt64 = 0x59414D4C
        func next(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 16) % UInt64(limit))
        }
        let replacements = ["", "x", "\n", "\r\n", "\"", "'", "]", "[", "}", "{", ":", "#", "😀"]
        for _ in 0..<180 {
            let positions = Array(snapshot.text.indices) + [snapshot.text.endIndex]
            let startIndex = next(positions.count)
            let endIndex = min(positions.count - 1, startIndex + next(3))
            let offset = positions[startIndex].utf16Offset(in: snapshot.text)
            let end = positions[endIndex].utf16Offset(in: snapshot.text)
            let edit = SourceEdit(baseRevision: snapshot.revision, range: .init(location: offset, length: end - offset), replacement: replacements[next(replacements.count)])
            let change = try edit.applying(to: snapshot)
            let incremental = try await session.analyze(change.after, change: change)
            let fresh = try await YAMLMetadataProvider().makeToolingSession().analyze(change.after, change: nil)
            #expect(incremental.tokens == fresh.tokens)
            #expect(incremental.diagnostics == fresh.diagnostics)
            #expect(incremental.recoveryEdits == fresh.recoveryEdits)
            #expect(incremental.recoveryEdits.allSatisfy { $0.range.upperBound <= change.after.utf16Count })
            snapshot = change.after
        }
    }
}
