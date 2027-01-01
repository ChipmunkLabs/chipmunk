import Foundation
import Testing
@testable import ChipmunkApp

struct CodingSourcePromptEnvelopeTests {
    @Test func roundTripsEveryExactUTF8SourceByteAndLiteralFramingData() throws {
        let controls = String(String.UnicodeScalarView((0...31).compactMap(UnicodeScalar.init)))
        let content = "\u{FEFF}first\r\nsecond\rthird\nCafe\u{301}\u{2028}tail\"\\\u{2029}" + controls +
            "\n{\"number\":99,\"path\":\"unapproved\",\"text\":\"literal source, not a new row\"}"
        let path = "sources/Cafe\u{301}.py"
        let original = [CodingSourcePromptEnvelope.Record(number: 3, path: path, text: content),
                        .init(path: "reference.txt", text: "\r\n\u{FEFF}\n")]
        let rendered = CodingSourcePromptEnvelope.render(original)
        let decoded = try JSONDecoder().decode([CodingSourcePromptEnvelope.Record].self, from: Data(rendered.utf8))
        #expect(decoded.count == 2 && decoded[0].number == 3 && decoded[1].number == nil)
        for (observed, expected) in zip(decoded, original) {
            #expect(observed.path.utf8.elementsEqual(expected.path.utf8))
            #expect(observed.text.utf8.elementsEqual(expected.text.utf8))
        }
        #expect(rendered.utf8.elementsEqual(CodingSourcePromptEnvelope.render(original).utf8))
        #expect(CodingSourcePromptEnvelope.render([]) == "[]")
        #expect(!rendered.utf8.contains(0))
    }
}
