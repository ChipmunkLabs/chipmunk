import Foundation
import SwiftUI

/// A single plain-text draft. Mailbox identity is explicit; never use an
/// unspecified "me", arbitrary recipients, headers, attachments or send API.
struct PluginGmailDraft: Equatable, Sendable {
    let mailbox: String
    let to: String
    let subject: String
    let body: String

    private static func validAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard text.utf8.count <= 254, parts.count == 2, (1...64).contains(parts[0].utf8.count),
              parts[0].first != ".", parts[0].last != ".", !parts[0].contains(".."),
              parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) })
        else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    // A joined emoji or Persian ZWNJ is natural text, not a bidi
    // control. Foundation's broad CharacterSet.controlCharacters contains
    // both; reject scalar controls and unsafe format characters explicitly.
    private static func unsafeHeaderScalar(_ scalar:UnicodeScalar,allowFolding:Bool=false)->Bool {
        if scalar.properties.isBidiControl{return true}
        switch scalar.properties.generalCategory {
        case .control:return !(allowFolding && [9,10].contains(scalar.value))
        case .format:return ![0x200c,0x200d].contains(scalar.value)
        default:return false
        }
    }

    func validate() throws {
        guard Self.validAddress(mailbox), Self.validAddress(to),
              !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              subject.utf8.count <= 256, subject.rangeOfCharacter(from:.newlines)==nil,
              !subject.unicodeScalars.contains(where:{Self.unsafeHeaderScalar($0)}),
              body.utf8.count <= 32 * 1024, !body.utf8.contains(0),
              !body.replacingOccurrences(of: "\r\n", with: "\n").utf8.contains(13) else {
            throw PluginIssue("Enter a single mailbox and recipient email, a single-line subject (up to 256 bytes) and a body up to 32 KiB with LF or CRLF line endings.")
        }
    }

    private var encodedSubject: String {
        var chunks = [String](), chunk = ""
        for scalar in subject.unicodeScalars {
            if chunk.utf8.count + String(scalar).utf8.count > 39 {
                chunks.append(chunk); chunk = ""
            }
            chunk.unicodeScalars.append(scalar)
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks.map { "=?UTF-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }
            .joined(separator: "\r\n ")
    }

    private var normalizedBody: String {
        body.replacingOccurrences(of: "\r\n", with: "\n")
    }

    var mime: Data {
        let lineBody = normalizedBody.replacingOccurrences(of: "\n", with: "\r\n")
        let encoded = Data(lineBody.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return Data(("From: \(mailbox)\r\nTo: \(to)\r\nSubject: \(encodedSubject)\r\n" +
                     "MIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\n" +
                     "Content-Transfer-Encoding: base64\r\n\r\n" + encoded).utf8)
    }

    /// Verify the exact mailbox using the same credential before the draft
    /// mutation; a path alone is not proof that the provider selected it.
    func profileRequest(_ account: PluginAccount) throws -> URLRequest {
        try validate()
        guard account.plugin == .gmail, account.method == .token else { throw PluginIssue.expired }
        var components = URLComponents(); components.scheme = "https"; components.host = "gmail.googleapis.com"
        components.path = "/gmail/v1/users/\(mailbox)/profile"
        guard let url = components.url else { throw PluginIssue.invalidResponse }
        var request = try PluginHTTP.request(url, bearer: account.token); request.httpMethod = "GET"
        return request
    }

    func request(_ account: PluginAccount, id: String? = nil) throws -> URLRequest {
        try validate()
        guard account.plugin == .gmail, account.method == .token else {
            throw PluginIssue("A Gmail access token with existing compose permission is required. Browser sign-in stays read-only.")
        }
        var path = "/gmail/v1/users/\(mailbox)/drafts"
        if let id {
            guard PluginGmailDraftReceipt.validID(id) else { throw PluginIssue.invalidResponse }
            path += "/" + id
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "gmail.googleapis.com"
        components.path = path
        if id != nil { components.queryItems = [.init(name: "format", value: "raw")] }
        guard let url = components.url else { throw PluginIssue.invalidResponse }
        var request = try PluginHTTP.request(url, bearer: account.token)
        if id == nil {
            struct Payload: Encodable { struct Message: Encodable { let raw: String }; let message: Message }
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(Payload(message: .init(raw: Self.base64URL(mime))))
        } else { request.httpMethod = "GET" }
        return request
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decodedURL(_ value: String) -> Data? {
        let unpadded = value.dropLast(value.reversed().prefix(while: { $0 == "=" }).count)
        let padding = value.utf8.count - unpadded.utf8.count
        guard !unpadded.isEmpty, padding <= 2, padding == 0 || value.utf8.count % 4 == 0,
              unpadded.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        var base = unpadded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base.append(String(repeating: "=", count: (4 - base.count % 4) % 4))
        guard let result = Data(base64Encoded: base), base64URL(result).utf8.elementsEqual(unpadded.utf8) else { return nil }
        return result
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 65 + 10
        case 97...102: return byte - 97 + 10
        default: return nil
        }
    }

    /// Strict bounded RFC 2045 body QP and RFC 2047 encoded-word Q.
    /// Provider re-encoding is allowed only when decoded reviewed UTF-8
    /// bytes match. Do not guess at malformed escapes/line folding.
    private static func quotedPrintable(_ value: Substring, word: Bool) -> Data? {
        let bytes = Array(value.utf8)
        guard bytes.count <= (word ? 75 : 256 * 1024) else { return nil }
        var output = Data(), index = 0, column = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 61 { // =HH or a body soft line break
                if !word, index + 1 < bytes.count, bytes[index + 1] == 10 {
                    guard column < 76 else { return nil }
                    index += 2; column = 0; continue
                }
                guard index + 2 < bytes.count, let hi = hex(bytes[index + 1]), let lo = hex(bytes[index + 2]),
                      word || column + 3 <= 76 else { return nil }
                output.append(hi * 16 + lo); index += 3; column += 3
                continue
            }
            if word {
                // RFC 2047 Q underscores denote spaces; unescaped
                // whitespace, controls and question marks are ambiguous.
                guard (33...126).contains(byte), byte != 63 else { return nil }
                output.append(byte == 95 ? 32 : byte)
            } else if byte == 10 {
                guard index == 0 || ![9, 32].contains(bytes[index - 1]) else { return nil }
                output.append(10); column = 0; index += 1; continue
            } else {
                guard byte == 9 || (32...126).contains(byte), column < 76 else { return nil }
                if [9, 32].contains(byte) && (index + 1 == bytes.count || bytes[index + 1] == 10) { return nil }
                output.append(byte); column += 1
            }
            index += 1
            guard output.count <= (word ? 256 : 64 * 1024) else { return nil }
        }
        guard output.count <= (word ? 256 : 64 * 1024) else { return nil }
        return output
    }

    private static func decodedSubject(_ value: String) -> String? {
        // RFC 2047 ignores only linear ASCII whitespace between adjacent
        // encoded words. Unicode spacing is literal/ambiguous, never
        // silently removed in a verified subject.
        let words = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if words.isEmpty { return "" }
        let b = "=?utf-8?b?", q = "=?utf-8?q?"
        if words.allSatisfy({ word in
            word.utf8.count <= 75 && word.hasSuffix("?=") &&
                (word.lowercased().hasPrefix(b) || word.lowercased().hasPrefix(q))
        }) {
            var bytes = Data()
            for word in words {
                let payload = word.dropFirst(b.count).dropLast(2)
                guard !payload.isEmpty else { return nil }
                let part: Data?
                if word.lowercased().hasPrefix(b) {
                    let encoded = String(payload)
                    guard let decoded = Data(base64Encoded: encoded),
                          decoded.base64EncodedString().utf8.elementsEqual(encoded.utf8) else { return nil }
                    part = decoded
                } else { part = quotedPrintable(payload, word: true) }
                // RFC 2047 encoded words carry complete characters. Never
                // stitch an incomplete UTF-8 sequence across two words.
                guard let part, String(data: part, encoding: .utf8) != nil,
                      bytes.count + part.count <= 256 else { return nil }
                bytes.append(part)
            }
            return String(data: bytes, encoding: .utf8)
        }
        // Mixed encoded/plain words have rendering semantics we don't
        // reconstruct. Never report literal equality on ambiguous RFC 2047.
        return value.contains("=?") || value.contains("?=") ? nil : value
    }

    private static func decodedBody(_ body: Substring, transfer: String) -> Data? {
        switch transfer.lowercased() {
        case "base64":
            guard body.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [9,10,32,43,47,61].contains($0) }) else { return nil }
            let compact = String(body.filter { !$0.isWhitespace })
            guard let decoded = Data(base64Encoded: compact), decoded.count <= 64 * 1024,
                  decoded.base64EncodedString().utf8.elementsEqual(compact.utf8) else { return nil }
            return decoded
        case "quoted-printable":
            return quotedPrintable(body, word: false)
        case "7bit":
            guard body.utf8.count <= 64 * 1024,
                  body.utf8.allSatisfy({ $0 == 9 || $0 == 10 || (32...126).contains($0) }),
                  body.split(separator: "\n", omittingEmptySubsequences: false).allSatisfy({ $0.utf8.count <= 998 }) else { return nil }
            return Data(body.utf8)
        default: return nil
        }
    }

    private static func plainUTF8(_ contentType: String) -> Bool {
        let linearWhitespace = CharacterSet(charactersIn: " \t")
        let parts = contentType.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: linearWhitespace).lowercased() }
        guard parts.count == 2, parts[0] == "text/plain" else { return false }
        let charset = parts[1].split(separator: "=", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: linearWhitespace) }
        return charset.count == 2 && charset[0] == "charset" && (charset[1] == "utf-8" || charset[1] == "\"utf-8\"")
    }

    /// Gmail may insert its own headers and fold subject lines. Verify the
    /// exact reviewed fields and decoded body rather than trusting an ID.
    func matches(raw: String) -> Bool {
        guard (try? validate()) != nil, raw.utf8.count < 256 * 1024, let data = Self.decodedURL(raw),
              let source = String(data: data, encoding: .utf8) else { return false }
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.utf8.contains(13), let divider = normalized.range(of: "\n\n"),
              divider.lowerBound.utf16Offset(in: normalized) <= 16 * 1024,
              !normalized[..<divider.lowerBound].unicodeScalars.contains(where:{
                  Self.unsafeHeaderScalar($0,allowFolding:true)
              }) else { return false }
        var headers = [String: [String]]()
        var key: String?
        let linearWhitespace = CharacterSet(charactersIn: " \t")
        let headerLines = normalized[..<divider.lowerBound].components(separatedBy: "\n")
        guard headerLines.count <= 100 else { return false }
        for line in headerLines {
            guard line.utf8.count <= 998 else { return false }
            if line.first == " " || line.first == "\t" {
                guard let key, let index = headers[key]?.indices.last else { return false }
                headers[key]?[index] += " " + line.trimmingCharacters(in: linearWhitespace)
            } else if let colon = line.firstIndex(of: ":") {
                let rawName = line[..<colon]
                guard !rawName.isEmpty, rawName.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return false }
                let name = rawName.lowercased()
                headers[name, default: []].append(line[line.index(after: colon)...].trimmingCharacters(in: linearWhitespace))
                key = name
            } else { return false }
        }
        // A single plain text message is all that was reviewed. Allow
        // only known non-routing server-generated identity/time metadata;
        // additional headers or thread/reply/receipt directives are not
        // verified equivalents, even if From/To/Subject/body match.
        let allowed: Set<String> = ["from", "to", "subject", "sender", "mime-version", "content-type", "content-transfer-encoding",
                                    "date", "message-id"]
        guard Set(headers.keys).isSubset(of: allowed),
              headers.values.allSatisfy({ $0.count == 1 }),
              headers["to"] == [to], headers["from"] == [mailbox],
              (headers["sender"] == nil || headers["sender"] == [mailbox]),
              let subjects = headers["subject"], subjects.count == 1, let decodedSubject = Self.decodedSubject(subjects[0]),
              decodedSubject.utf8.elementsEqual(subject.utf8),
              headers["mime-version"] == ["1.0"], headers["content-disposition"] == nil,
              let types = headers["content-type"], types.count == 1, Self.plainUTF8(types[0]),
              let transfers = headers["content-transfer-encoding"], transfers.count == 1,
              let decoded = Self.decodedBody(normalized[divider.upperBound...], transfer: transfers[0]),
              let text = String(data: decoded, encoding: .utf8) else { return false }
        let normalizedReadbackBody = text.replacingOccurrences(of: "\r\n", with: "\n")
        return !normalizedReadbackBody.utf8.contains(13) && normalizedReadbackBody.utf8.elementsEqual(normalizedBody.utf8)
    }
}

struct PluginGmailDraftReceipt: Equatable, Sendable, Decodable {
    struct Message: Equatable, Sendable, Decodable { let id: String; let labelIds: [String]?; let raw: String? }
    let id: String
    let message: Message

    /// Gmail write evidence must be a single bounded JSON object with
    /// unique decoded keys before either Foundation decoder sees it. A
    /// duplicated actor/id/raw field is ambiguous, not a verified receipt.
    static func validateJSON(_ bytes:Data) throws {
        do { try CustomMCPStrictJSON.validateObject(bytes,maxBytes:512*1024,maxDepth:24,maxNodes:16_384) }
        catch { throw PluginIssue.invalidResponse }
    }

    static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }
    }

    func matches(_ draft: PluginGmailDraft) -> Bool {
        Self.validID(id) && Self.validID(message.id) && message.labelIds?.contains("DRAFT") == true &&
            message.labelIds?.contains("SENT") == false && message.raw.map(draft.matches(raw:)) == true
    }
}

struct PluginGmailDraftPreview: Identifiable, Equatable {
    let id = UUID()
    let project: UUID
    let ticket: PluginLibrary.Ticket
    let grant: UUID
    let draft: PluginGmailDraft
    let expires = Date().addingTimeInterval(300)
}

/// The exact raw MIME is verified within the adapter/task, then omitted
/// from the process-local display outcome. Only the draft ID is needed.
struct PluginGmailDraftDisplayReceipt: Equatable, Sendable { let id:String }
enum PluginGmailDraftOutcome: Equatable {
    case created(PluginGmailDraftDisplayReceipt), uncertain, notSent
}

extension PluginTools {
    /// Fixed Gmail REST endpoints only. No new OAuth scopes are requested.
    /// Read the created draft back for confirmation; never send or retry it.
    static func createGmailDraft(_ account: PluginAccount, draft: PluginGmailDraft,
                                 transport: @Sendable (URLRequest) async throws -> Data = { try await PluginHTTP.send($0).data },
                                 beforeMutation: @escaping PluginMutationGate)
        async throws -> PluginGmailDraftReceipt {
        try Task.checkCancellation()
        struct MailboxProfile: Decodable { let emailAddress: String }
        let profile = try await transport(draft.profileRequest(account))
        try PluginGmailDraftReceipt.validateJSON(profile)
        guard let identity = try? JSONDecoder().decode(MailboxProfile.self, from: profile),
              identity.emailAddress.caseInsensitiveCompare(draft.mailbox) == .orderedSame else {
            throw PluginIssue("The Gmail token could not verify the exact requested draft mailbox.")
        }
        let mutation = try draft.request(account)
        try await beforeMutation()
        try Task.checkCancellation()
        let response = try await transport(mutation)
        try PluginGmailDraftReceipt.validateJSON(response)
        guard let created = try? JSONDecoder().decode(PluginGmailDraftReceipt.self, from: response),
              PluginGmailDraftReceipt.validID(created.id), PluginGmailDraftReceipt.validID(created.message.id)
        else { throw PluginIssue.invalidResponse }
        try Task.checkCancellation()
        let verifiedBytes = try await transport(draft.request(account, id: created.id))
        try PluginGmailDraftReceipt.validateJSON(verifiedBytes)
        guard let verified = try? JSONDecoder().decode(PluginGmailDraftReceipt.self, from: verifiedBytes),
              verified.id == created.id, verified.message.id == created.message.id, verified.matches(draft)
        else { throw PluginIssue.invalidResponse }
        return verified
    }
}

struct PluginGmailDraftWriteView: View {
    @ObservedObject var library: PluginLibrary
    let project: UUID
    let projectName: String
    @Environment(\.dismiss) private var dismiss
    @State private var mailbox = ""
    @State private var to = ""
    @State private var subject = ""
    @State private var text = ""
    @State private var error: String?
    @State private var previewID:UUID?
    @State private var confirmedID:UUID?

    private var inScope: Bool { library.projectID == project && library.supportsGmailDraftCreation && library.canUse(.gmail) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Gmail draft").font(.title2.bold())
            Text(verbatim: projectName).foregroundStyle(Color.readableSecondary)
            Text("Destination: gmail.googleapis.com · Drafts only, never Send").font(.callout.monospaced())
            if let confirmedID, library.isGmailDraftSending(confirmedID) {
                HStack { ProgressView().controlSize(.small); Text("Checking Gmail draft…") }
            } else if let confirmedID, let outcome = library.gmailDraftOutcome(for:confirmedID) {
                switch outcome {
                case .created(let receipt):
                    Label("Draft created and verified", systemImage: "checkmark.circle.fill")
                    Text("Draft ID: \(receipt.id)").font(.caption.monospaced()).textSelection(.enabled)
                    Link("Open Gmail Drafts", destination: URL(string: "https://mail.google.com/")!)
                case .uncertain:
                    Text("Gmail did not confirm the outcome. Check Drafts before trying again; the draft may already exist. Nothing is sent to recipients by this tool.").foregroundStyle(.orange)
                case .notSent:
                    Text("No draft mutation was dispatched. Verify the exact mailbox, token permission and receipt storage before reviewing again.")
                }
            } else if confirmedID != nil {
                Text("This action's receipt is no longer available in the current project/connection. Check your Gmail Drafts before reviewing another creation.")
                    .foregroundStyle(.orange)
            } else if !inScope {
                Text("The project or token connection changed. Close this window and start again.")
            } else if !library.canCreateGmailDraft {
                Text("Allow draft creation in this project? Each exact draft still requires its own confirmation. Use a user access token that already has Gmail compose permission; this never changes the browser OAuth scopes.")
                Button("Allow draft creation in project") { library.setGmailDraftAllowed(true, project: project) }
                    .buttonStyle(ActionStyle(.primary))
            } else if let preview = library.gmailDraftPreview, preview.project == project, preview.id == previewID {
                Text("Review the exact draft").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Mailbox: \(preview.draft.mailbox)")
                        Text("To: \(preview.draft.to)")
                        Text(verbatim: preview.draft.subject).font(.headline)
                        Text(verbatim: preview.draft.body)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 250)
                Text("This saves a draft to the selected mailbox, not to the recipient. Chipmunk verifies the mailbox profile using the same token before saving. Your token must authorize that mailbox and profile read. Confirm once within five minutes.")
                    .foregroundStyle(Color.readableSecondary)
                HStack {
                    Button("Edit draft") { discardOwnPreview() }.buttonStyle(ActionStyle())
                    Spacer()
                    Button("Save to Gmail Drafts") {
                        if inScope,library.confirmGmailDraft(preview.id) { confirmedID=preview.id; previewID=nil }
                        else { error=library.providerWriteBlockedMessage ?? "Preview expired or access changed. Review again."; discardOwnPreview() }
                    }.buttonStyle(ActionStyle(.primary))
                }
            } else {
                TextField("Mailbox email (token owner)", text: $mailbox).workspaceField()
                TextField("Recipient email", text: $to).workspaceField()
                TextField("Subject", text: $subject).workspaceField()
                Text("Plain-text body").font(.headline)
                TextEditor(text: $text).frame(height: 130).border(Color.secondary.opacity(0.3))
                Button("Review draft…") {
                    error = nil
                    do { previewID=try library.prepareGmailDraft(.init(mailbox:mailbox,to:to,subject:subject,body:text)).id }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
            if let error { Text(error).foregroundStyle(.orange) }
            Divider()
            HStack {
                if inScope && library.canCreateGmailDraft && !library.gmailDraftSending {
                    Button("Revoke draft access") { library.setGmailDraftAllowed(false, project: project) }
                        .buttonStyle(ActionStyle(.quiet))
                }
                Spacer()
                Button(confirmedID != nil ? "Done" : "Cancel") { discardOwnPreview(); dismiss() }
                    .buttonStyle(ActionStyle())
            }
        }.padding(24).frame(width: 510)
            .onDisappear { discardOwnPreview() }
    }

    private func discardOwnPreview() {
        if let previewID { library.discardGmailDraftPreview(previewID) }
        previewID=nil
    }
}
