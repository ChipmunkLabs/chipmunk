import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingSyntaxColorTests {
    private func values(_ line: String, _ tokens: [CodingSyntaxColor.Token]) -> [String] {
        tokens.compactMap { token in
            Range(token.range, in: line).map { String(line[$0]) + ":" + token.kind.rawValue }
        }
    }
    @Test func lexicalStringsCommentsAndUnicodePreserveExactRanges() throws {
        let source = ["return \"café # 🦊\" # literal comment", "x = 42", "def calculate(value):"]
        let doc = try CodingSyntaxColor.tokenize(lines: source, path: "fixture.py")
        #expect(values(source[0], doc.lines[1] ?? []) == ["return:keyword", "\"café # 🦊\":string", "# literal comment:comment"])
        #expect(values(source[1], doc.lines[2] ?? []) == ["42:number"])
        #expect(values(source[2], doc.lines[3] ?? []).contains("def:keyword"))
        let text = source[0]
        let hitRange = (text as NSString).range(of: "café")
        let match = CodingSourceSearch.Match(line: 1, range: hitRange, column: 9)
        let attributed = CodingSyntaxColor.attributed(text, tokens: doc.lines[1] ?? [], dark: true, find: [match], selected: match)
        #expect(String(attributed.characters).utf8.elementsEqual(text.utf8))
        #expect(!doc.partial)
        #expect(try CodingSyntaxColor.tokenize(lines: source, path: "fixture.txt").lines.isEmpty)
    }
    @Test func nestedBlockAndMultilineStringsAreBoundedWithoutMislabelingInnerKeywords() throws {
        let lines = ["let value = /* start", "/* nested */ if 42", "end */ 3", "let doc = \"\"\"", "return inside", "\"\"\"", "return value"]
        let doc = try CodingSyntaxColor.tokenize(lines: lines, path: "fixture.swift")
        #expect(values(lines[1], doc.lines[2] ?? []) == ["/* nested */ if 42:comment"])
        #expect(values(lines[2], doc.lines[3] ?? []) == ["end */:comment","3:number"])
        #expect(values(lines[4], doc.lines[5] ?? []) == ["return inside:string"])
        #expect(values(lines[6], doc.lines[7] ?? []) == ["return:keyword"])
        let lifetime = "fn borrow<'a>(value: &'a str) -> &'a str { return value; }"
        let rust = try CodingSyntaxColor.tokenize(lines: [lifetime], path: "fixture.rs")
        #expect(values(lifetime, rust.lines[1] ?? []).contains("return:keyword"))
        #expect(!values(lifetime, rust.lines[1] ?? []).contains { $0.hasSuffix(":string") })
        let many = Array(repeating: "let x = 42", count: 20_000)
        let bounded = try CodingSyntaxColor.tokenize(lines: many, path: "fixture.swift")
        #expect(bounded.partial && bounded.lines.values.reduce(0, { $0 + $1.count }) <= CodingSyntaxColor.maximumTokens)
    }
    @Test func semanticTokenColorsRemainReadableOnCuratedSurfaces() {
        for kind in [CodingSyntaxColor.Kind.keyword, .string, .number, .comment] {
            for style in WorkspaceSurfaceStyle.allCases {
                for dark in [true, false] {
                    #expect(kind.accent(dark: dark).contrast(with: style.surface(dark: dark)) >= 4.5)
                }
            }
        }
    }
}
