import Foundation

/// A deterministic JSON representation of explicitly reviewed source text.
/// Unlike visual chat quoting, this never normalizes CRLF, a lone CR,
/// Unicode line separators, BOM, or canonically equivalent scalar spelling.
/// It is only prompt framing, not source access or edit authority.
enum CodingSourcePromptEnvelope {
    struct Record: Codable {
        let number: Int?
        let path: String
        let text: String
        init(number: Int? = nil, path: String, text: String) {
            self.number = number; self.path = path; self.text = text
        }
    }

    static func render(_ records: [Record]) -> String {
        var output: [UInt8] = [91] // [
        for (offset, row) in records.enumerated() {
            if offset != 0 { output.append(44) }
            output.append(123)
            if let number = row.number {
                output.append(contentsOf: "\"number\":".utf8)
                output.append(contentsOf: String(number).utf8)
                output.append(44)
            }
            output.append(contentsOf: "\"path\":".utf8)
            appendQuoted(row.path, to: &output)
            output.append(contentsOf: ",\"text\":".utf8)
            appendQuoted(row.text, to: &output)
            output.append(125)
        }
        output.append(93)
        // Every non-ASCII byte was copied from valid Swift String UTF-8.
        return String(decoding: output, as: UTF8.self)
    }

    private static func appendQuoted(_ text: String, to output: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        output.append(34)
        for byte in text.utf8 {
            switch byte {
            case 34, 92: output.append(92); output.append(byte)
            case 8: output.append(contentsOf: [92, 98])  // \b
            case 9: output.append(contentsOf: [92, 116]) // \t
            case 10: output.append(contentsOf: [92, 110]) // \n
            case 12: output.append(contentsOf: [92, 102]) // \f
            case 13: output.append(contentsOf: [92, 114]) // \r
            case 0...31:
                // Escape every ASCII control byte by its exact value.
                // No newline splitting, Unicode normalization or lossy decode.
                output.append(contentsOf: [92, 117, 48, 48, hex[Int(byte >> 4)], hex[Int(byte & 15)]])
            default: output.append(byte)
            }
        }
        output.append(34)
    }
}
