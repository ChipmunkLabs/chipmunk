import ChipmunkCore
import Foundation
import CoreFoundation

enum CloudProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAI = "OpenAI API", anthropic = "Anthropic API", gemini = "Gemini API", grok = "Grok API", plan = "ChatGPT plan"
    var id: Self { self }
    var host: String {
        switch self {
        case .openAI, .plan: return "api.openai.com"
        case .anthropic: return "api.anthropic.com"
        case .gemini: return "generativelanguage.googleapis.com"
        case .grok: return "api.grok.com"
        }
    }
    var billing: String {
        switch self {
        case .openAI: return "OpenAI API credits or pay-as-you-go"
        case .anthropic: return "Anthropic API credits or pay-as-you-go"
        case .gemini: return "Google Gemini API tier or pay-as-you-go"
        case .grok: return "xAI Grok API credits or pay-as-you-go"
        case .plan: return "ChatGPT plan allowance or credits"
        }
    }
    var usage: URL {
        switch self {
        case .openAI: return URL(string: "https://platform.openai.com/usage")!
        case .anthropic: return URL(string: "https://platform.claude.com/usage")!
        case .gemini: return URL(string: "https://aistudio.google.com/usage")!
        case .grok: return URL(string: "https://console.x.ai/")!
        case .plan: return URL(string: "https://chatgpt.com/#settings/Usage")!
        }
    }
}

enum CloudIssue: LocalizedError, Equatable {
    case denied, quota, invalid, transport, interrupted, tooLarge, expired, identity
    case outputLimit, requestedOutputTooHigh, contextLimit, filtered, overloaded, unsupportedOutput, emptyReply, unknown(Int)

    var interruptedReply: Bool { self == .interrupted || self == .outputLimit }
    var errorDescription: String? {
        switch self {
        case .denied: return "Access denied. Check the account, model and granted permissions."
        case .quota: return "The provider reported a rate or usage limit. Check usage before trying again."
        case .invalid: return "The provider didn’t accept this request. Check model and input compatibility."
        case .transport: return "Couldn’t complete the connection. Check the provider before resubmitting."
        case .interrupted: return "The stream stopped before a complete answer arrived. The provider may still count this request."
        case .tooLarge: return "Input or response exceeded Chipmunk’s limits."
        case .requestedOutputTooHigh: return "The requested output is above this model's advertised output limit. Choose a smaller budget and review again; no request was sent."
        case .outputLimit: return "The provider stopped at its output limit. Partial text was kept; review a smaller context or a larger permitted output budget before trying again."
        case .contextLimit: return "The provider reported a context limit. Remove earlier messages or shorten the prompt, then review a new request."
        case .filtered: return "The provider reported a content or safety filter. No complete answer was returned."
        case .overloaded: return "The provider is temporarily overloaded or unavailable. Check its status before reviewing another request."
        case .unsupportedOutput: return "The provider returned an unsupported output type. No tool action was taken."
        case .emptyReply: return "The provider finished without visible response text."
        case .expired: return "The account or conversation changed. Review the request again."
        case .identity: return "Couldn’t verify this ChatGPT login or its plan permission. Reconnect and grant plan usage."
        case .unknown(let code): return "The provider returned HTTP \(code). No other provider was tried."
        }
    }
    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw Self.transport }
        switch http.statusCode {
        case 200..<300: return
        case 400, 404, 422: throw Self.invalid
        case 413: throw Self.tooLarge
        case 503, 529: throw Self.overloaded
        case 401, 403: throw Self.denied
        case 402, 429: throw Self.quota
        default: throw Self.unknown(http.statusCode)
        }
    }
}

/// Only explicit model catalog metadata; never a pricing or remaining quota.
struct CloudModelLimits: Equatable, Sendable {
    let input: Int?
    let output: Int?
    static func count(_ value: Any?) -> Int? {
        guard let value=value as? NSNumber,CFGetTypeID(value) != CFBooleanGetTypeID() else {return nil}
        let number=value.doubleValue
        guard number.isFinite,number.rounded(.towardZero)==number,(1...100_000_000).contains(number) else{return nil}
        return Int(number)
    }
    init?(provider:CloudProvider,entry:[String:Any]) {
        if provider == .gemini {input=Self.count(entry["inputTokenLimit"]);output=Self.count(entry["outputTokenLimit"])}
        else if provider == .anthropic {input=Self.count(entry["max_input_tokens"]);output=Self.count(entry["max_tokens"])}
        else {return nil}
        guard input != nil || output != nil else{return nil}
    }
}

struct CloudModelCatalog: Sendable {
    let names:[String]
    let limits:[String:CloudModelLimits]
}

struct CloudTurn: Sendable {
    static let maximumTextBytes = 96_000
    static let maximumBodyBytes = 8 * 1024 * 1024
    let id = UUID()
    let provider: CloudProvider
    let model: String
    let connection: UUID
    let chatID: String?
    let nextEvent: Int?
    let projectID: UUID?
    let prompt: String
    let context: [ChatMessage]
    let baseInstructions: String
    let instructions: String
    let projectBrief: ProjectBriefReview?
    let budget: Int
    let catalogLimits: CloudModelLimits?
    let reviewedAt: Date
    let expires: Date
    let monotonicDeadline: ContinuousClock.Instant
    /// Memory-only immutable snapshots. Neither field is encoded in history
    /// or sent except for the chosen context and normalized image bytes.
    let reviewedPrior: [ChatMessage]?
    let images: [CloudImageAttachment]

    init(provider: CloudProvider, model: String, connection: UUID, chatID: String?, nextEvent: Int?,
         prompt: String, context: [ChatMessage], instructions: String, budget: Int, expires: Date,
         reviewedPrior: [ChatMessage]? = nil, images: [CloudImageAttachment] = [], projectID: UUID? = nil,
         projectBrief: ProjectBriefReview? = nil, catalogLimits:CloudModelLimits? = nil,
         reviewedAt: Date = Date(), monotonicStart: ContinuousClock.Instant = .now) {
        self.provider = provider; self.model = model; self.connection = connection
        self.chatID = chatID; self.nextEvent = nextEvent; self.projectID = projectID
        self.prompt = prompt; self.context = context
        self.baseInstructions = instructions
        self.instructions = ProjectBriefReview.instructions(base: instructions, review: projectBrief) ?? instructions
        self.projectBrief = projectBrief
        self.budget = budget; self.catalogLimits=catalogLimits; self.reviewedAt = reviewedAt; self.expires = expires
        let remaining = expires.timeIntervalSince(reviewedAt)
        monotonicDeadline = monotonicStart.advanced(by: .seconds(remaining.isFinite ? max(0,min(300,remaining)) : 0))
        self.reviewedPrior = reviewedPrior; self.images = images
    }

    func isUnexpired(now: Date = Date(), monotonic: ContinuousClock.Instant = .now) -> Bool {
        now >= reviewedAt && now < expires && monotonic < monotonicDeadline
    }

    var bytes: Int { context.reduce(prompt.utf8.count + instructions.utf8.count) { $0 + $1.content.utf8.count } }
    var imageBytes: Int { images.reduce(0) { $0 + $1.bytes } }
    var receipt: InferenceReceipt {
        InferenceReceipt(provider: provider.rawValue, model: model, remote: true,
                         projectBriefReviewed: projectBrief == nil ? nil : true)
    }

    func matchesProject(_ project: ChatProjects.Project?) -> Bool {
        projectID == project?.id && (projectBrief?.matches(project) ?? true)
    }

    /// Approval is possible only for a proposal made from the actual
    /// transcript snapshot. Direct wire-format test fixtures can't authorize
    /// an inference simply by constructing a CloudTurn.
    func matchesBeforeAppend(_ session: Session?) -> Bool {
        guard let reviewedPrior, chatID == session?.id, nextEvent == session?.nextEvent,
              LocalContextPlan.sameMessages(reviewedPrior, session?.messages ?? []) else { return false }
        let ids = Set(context.map(\.id))
        let ordered = reviewedPrior.filter { $0.state == .complete && ids.contains($0.id) }
        return context.count == ids.count && LocalContextPlan.sameMessages(context, ordered)
    }

    func matchesAfterAppend(_ session: Session) -> Bool {
        guard let reviewedPrior, chatID == nil || session.id == chatID,
              nextEvent == nil || (nextEvent! < Int.max && session.nextEvent == nextEvent! + 1),
              session.messages.count == reviewedPrior.count + 1, let last = session.messages.last,
              last.id == id, last.role == .user, last.state == .complete, last.reviewedContext == true,
              last.reviewedImageCount == (images.isEmpty ? nil : images.count),
              last.content.utf8.elementsEqual(prompt.utf8),
              LocalContextPlan.sameMessages(reviewedPrior, Array(session.messages.dropLast())) else { return false }
        return true
    }

    func body() throws -> Data {
        guard bytes <= Self.maximumTextBytes, !prompt.isEmpty, !model.isEmpty,
              [512, 1024, 2048, 4096, 8192].contains(budget),
              context.allSatisfy({ $0.state == .complete }) else { throw CloudIssue.tooLarge }
        guard projectBrief == nil || projectBrief?.projectID == projectID else { throw CloudIssue.expired }
        if let maximum=catalogLimits?.output,provider != .plan,budget>maximum {throw CloudIssue.requestedOutputTooHigh}
        try CloudImageAttachment.validate(images)
        guard images.isEmpty || CloudImageCapability.supports(provider, model: model) else { throw CloudImageAttachment.Issue.unsupported }
        let prior: [[String: Any]] = context.map { ["role": $0.role.rawValue, "content": $0.content] }
        let messages = prior + [["role": "user", "content": prompt]]
        var data: [String: Any] = ["model": model, "stream": true]
        if provider == .anthropic {
            data["max_tokens"] = budget
            data["system"] = instructions
            if images.isEmpty { data["messages"] = messages }
            else {
                var blocks: [[String: Any]] = images.map { ["type": "image", "source": [
                    "type": "base64", "media_type": CloudImageAttachment.mimeType, "data": $0.base64]] }
                blocks.append(["type": "text", "text": prompt])
                data["messages"] = prior + [["role": "user", "content": blocks]]
            }
        } else if provider == .gemini {
            var contents: [[String: Any]] = context.map {
                ["role": $0.role == .assistant ? "model" : "user", "parts": [["text": $0.content]]]
            }
            var parts: [[String: Any]] = images.map { ["inlineData": [
                "mimeType": CloudImageAttachment.mimeType, "data": $0.base64]] }
            parts.append(["text": prompt])
            contents.append(["role": "user", "parts": parts])
            data = ["contents": contents, "systemInstruction": ["parts": [["text": instructions]]],
                    "generationConfig": ["maxOutputTokens": budget, "candidateCount": 1, "responseModalities": ["TEXT"]]]
        } else {
            data["store"] = false
            data["instructions"] = instructions
            if images.isEmpty { data["input"] = messages }
            else {
                var parts: [[String: Any]] = images.map { [
                    "type": "input_image", "image_url": $0.dataURL, "detail": "high"] }
                parts.append(["type": "input_text", "text": prompt])
                data["input"] = prior + [["role": "user", "content": parts]]
            }
            if provider != .plan { data["max_output_tokens"] = budget }
            if provider == .grok { data["tools"] = [] as [String]; data["tool_choice"] = "none" }
        }
        let encoded = try JSONSerialization.data(withJSONObject: data, options: .withoutEscapingSlashes)
        guard encoded.count <= Self.maximumBodyBytes else { throw CloudIssue.tooLarge }
        return encoded
    }
}

struct CloudTransport: Sendable {
    private static let isolated: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config, delegate: PluginHTTP.NoRedirects(), delegateQueue: nil)
    }()
    let session: URLSession
    init(session: URLSession? = nil) { self.session = session ?? Self.isolated }

    static func validModel(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count < 200 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        } && value != "." && value != ".."
    }

    static func request(_ provider: CloudProvider, token: String, turn: CloudTurn? = nil,
                        page: String? = nil) throws -> URLRequest {
        try LocalCredentials.validate(token)
        if let turn { guard provider == turn.provider else { throw CloudIssue.denied } }
        guard page == nil || ((provider == .gemini || provider == .anthropic) && turn == nil) else { throw CloudIssue.invalid }
        var components = URLComponents()
        components.scheme = "https"
        components.host = provider.host
        if provider == .gemini {
            if let turn {
                guard validModel(turn.model) else { throw CloudIssue.invalid }
                components.path = "/v1beta/models/\(turn.model):streamGenerateContent"
                components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            } else {
                components.path = "/v1beta/models"
                components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
                if let page {
                    guard !page.isEmpty, page.utf8.count <= 2048 else { throw CloudIssue.invalid }
                    components.queryItems?.append(URLQueryItem(name: "pageToken", value: page))
                }
            }
        } else {
            let resource = turn == nil ? (provider == .grok ? "language-models" : "models") :
                (provider == .anthropic ? "messages" : "responses")
            components.path = "/v1/\(resource)"
            if provider == .anthropic,turn == nil {
                components.queryItems=[URLQueryItem(name:"limit",value:"100")]
                if let page {
                    guard !page.isEmpty,page.utf8.count<=2048,
                          page.rangeOfCharacter(from:.controlCharacters)==nil else{throw CloudIssue.invalid}
                    components.queryItems?.append(URLQueryItem(name:"after_id",value:page))
                }
            }
        }
        if let items=components.queryItems {
            // Opaque page cursors can contain '+', '&' or '='. Preserve
            // their exact value rather than treating '+' as form-space.
            let allowed=CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let encoded=items.compactMap { item -> String? in
                guard let key=item.name.addingPercentEncoding(withAllowedCharacters:allowed),
                      let value=item.value?.addingPercentEncoding(withAllowedCharacters:allowed) else{return nil}
                return key+"="+value
            }
            guard encoded.count==items.count else{throw CloudIssue.invalid}
            components.percentEncodedQuery=encoded.joined(separator:"&")
        }
        guard let url = components.url, url.host == provider.host else { throw CloudIssue.invalid }
        var request = URLRequest(url: url)
        request.timeoutInterval = turn == nil ? 20 : 150
        if provider == .anthropic {
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            request.setValue(token, forHTTPHeaderField: "x-api-key")
        } else if provider == .gemini {
            request.setValue(token, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if let turn {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = try turn.body()
        }
        return request
    }

    static func catalog(_ provider:CloudProvider,data:Data) throws -> (names:[String],page:String?) {
        let result=try detailedCatalog(provider,data:data)
        return (result.catalog.names,result.page)
    }

    static func detailedCatalog(_ provider:CloudProvider,data:Data) throws -> (catalog:CloudModelCatalog,page:String?) {
        guard data.count<=2_097_152,let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows=object[provider == .gemini || provider == .grok ? "models":"data"] as? [[String:Any]],
              rows.count<=1000 else{throw CloudIssue.invalid}
        var names=Set<String>(),limits:[String:CloudModelLimits]=[:],conflicting=Set<String>(),ambiguous=Set<String>()
        for row in rows {
            let id:String
            if provider == .gemini {
                guard let name=row["name"] as? String,name.hasPrefix("models/"),
                      (row["supportedGenerationMethods"] as? [String])?.contains("generateContent")==true else{continue}
                let model=String(name.dropFirst(7)), lower=model.lowercased()
                guard lower.hasPrefix("gemini-"), !["-tts","-image","-audio","-native-audio","-live","robotics"].contains(where:{lower.contains($0)}),validModel(model) else{continue}
                id=model
            } else {
                if provider == .grok {
                    guard (row["input_modalities"] as? [String])?.contains("text")==true,
                          (row["output_modalities"] as? [String])?.contains("text")==true else{continue}
                }
                guard let value=row["id"] as? String,LocalModelCatalog.validIdentifier(value),
                      value.utf8.count<200,!value.contains(where:\.isWhitespace) else{continue}
                id=value
            }
            if ambiguous.contains(id){continue}
            if let previous=names.firstIndex(of:id) {
                if !names[previous].utf8.elementsEqual(id.utf8) {
                    names.remove(id);limits.removeValue(forKey:id);ambiguous.insert(id);continue
                }
                if limits[id] != CloudModelLimits(provider:provider,entry:row) {
                    limits.removeValue(forKey:id);conflicting.insert(id)
                }
            } else if !conflicting.contains(id),let metadata=CloudModelLimits(provider:provider,entry:row) {
                limits[id]=metadata
            }
            names.insert(id)
        }
        guard ambiguous.isEmpty else{throw CloudIssue.invalid}
        let page:String?
        if provider == .gemini {
            let value=object["nextPageToken"]
            guard value==nil || value is String else{throw CloudIssue.invalid}
            page=value as? String
        } else if provider == .anthropic,let value=object["has_more"] {
            guard let flag=value as? NSNumber,CFGetTypeID(flag)==CFBooleanGetTypeID() else{throw CloudIssue.invalid}
            if flag.boolValue {guard let id=object["last_id"] as? String,!id.isEmpty else{throw CloudIssue.invalid};page=id}
            else {page=nil}
        } else {page=nil}
        return (.init(names:names.sorted(),limits:limits),page)
    }

    func list(_ provider:CloudProvider,token:String) async throws -> [String] {
        try await listDetailed(provider,token:token).names
    }

    func listDetailed(_ provider:CloudProvider,token:String) async throws -> CloudModelCatalog {
        do {
            var names=Set<String>(),seen=Set<String>(),page:String?,limits:[String:CloudModelLimits]=[:]
            var ambiguous=Set<String>(),conflicting=Set<String>(),total=0
            for _ in 0..<10 {
                try Task.checkCancellation()
                let request=try Self.request(provider,token:token,page:page)
                let (bytes,response)=try await session.bytes(for:request)
                defer{bytes.task.cancel()}
                guard response.url==request.url else{throw CloudIssue.transport}
                try CloudIssue.check(response)
                var data=Data()
                for try await byte in bytes {total+=1;guard total<=2_097_152 else{throw CloudIssue.tooLarge};data.append(byte)}
                let result=try Self.detailedCatalog(provider,data:data)
                for id in result.catalog.names {
                    if ambiguous.contains(id){continue}
                    if let previous=names.firstIndex(of:id) {
                        if !names[previous].utf8.elementsEqual(id.utf8){names.remove(id);limits.removeValue(forKey:id);ambiguous.insert(id);continue}
                        if limits[id] != result.catalog.limits[id] {limits.removeValue(forKey:id);conflicting.insert(id)}
                    } else if !conflicting.contains(id),let metadata=result.catalog.limits[id]{limits[id]=metadata}
                    names.insert(id)
                }
                guard let next=result.page,!next.isEmpty else{
                    guard ambiguous.isEmpty else{throw CloudIssue.invalid}
                    guard !names.isEmpty else{throw CloudIssue.denied}
                    return .init(names:names.sorted(),limits:limits)
                }
                guard seen.insert(next).inserted else{throw CloudIssue.invalid}
                page=next
            }
            throw CloudIssue.tooLarge
        } catch let error as CloudIssue{throw error}
        catch{try Task.checkCancellation();throw CloudIssue.transport}
    }

    func stream(_ turn: CloudTurn, token: String,
                reportUsage: @escaping @Sendable (InferenceReceipt) async -> Void = { _ in },
                receive: @Sendable (String) async -> Void) async throws -> InferenceReceipt {
        let request = try Self.request(turn.provider, token: token, turn: turn)
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard response.url == request.url else { throw CloudIssue.transport }
            try CloudIssue.check(response)
            guard response.mimeType == "text/event-stream" else { throw CloudIssue.interrupted }
            var parser = CloudStream(turn: turn)
            var framing = SSEWireFramer(maximumLineBytes: 2_097_152, maximumEventBytes: 2_097_152,
                                        maximumStreamBytes: 8_388_608)
            // Report only actual provider counts, including those on a
            // recognized terminal failure event, before the failure escapes.
            func consume(_ output: SSEWireFramer.Output, parser: inout CloudStream) async throws {
                switch output {
                case .event(let event):
                    let before = parser.receipt
                    do {
                        let delta = try parser.consume(event)
                        if parser.receipt != before { await reportUsage(parser.receipt) }
                        if let delta { await receive(delta) }
                    } catch {
                        if parser.receipt != before { await reportUsage(parser.receipt) }
                        throw error
                    }
                case .malformed: throw CloudIssue.interrupted
                }
            }
            for try await byte in bytes {
                if let output = try framing.feed(byte) {
                    try Task.checkCancellation()
                    try await consume(output, parser: &parser)
                    if parser.complete { return parser.receipt }
                }
            }
            if let output = framing.finish() { try await consume(output, parser: &parser) }
            if !parser.complete { try parser.endOfStream() }
            return parser.receipt
        } catch let error as CloudIssue { throw error }
        catch is SSEWireFramer.Issue { try Task.checkCancellation(); throw CloudIssue.tooLarge }
        catch { try Task.checkCancellation(); throw CloudIssue.transport }
    }
}

/// Assemble SSE data fields without interpreting arbitrary event names or
/// exposing IDs/raw errors. CRLF, heartbeat comments and multi-line JSON are
/// supported; each event remains bounded by the same per-line limit.
struct CloudSSEFrame {
    static let maximumEventBytes = 2_097_152
    private var framer = SSEDataEventFramer(maximumEventBytes: Self.maximumEventBytes)
    mutating func feed(_ line: String) throws -> String? {
        do { return try framer.feed(line) }
        catch { throw CloudIssue.tooLarge }
    }
    mutating func finish() -> String? { framer.finish() }
}

struct CloudStream {
    private(set) var receipt: InferenceReceipt
    private let provider: CloudProvider
    private var acceptedStop = false
    private var textBytes = 0
    private var visibleText = false
    private var doneSeen = false
    private var terminalIssue: CloudIssue?
    private(set) var complete = false
    init(turn: CloudTurn) { receipt = turn.receipt; provider = turn.provider }

    mutating func consume(_ line: String) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5)
        if let terminalIssue { throw terminalIssue }
        guard !complete, !doneSeen else { throw CloudIssue.interrupted }
        if payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
            guard provider == .gemini, acceptedStop else { throw CloudIssue.interrupted }
            doneSeen = true
            return nil
        }
        guard let item = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { throw CloudIssue.interrupted }
        if let error = item["error"], !(error is NSNull) {
            throw classifyError(error)
        }
        if provider == .gemini { return try consumeGemini(item) }
        guard let type = item["type"] as? String else { throw CloudIssue.interrupted }
        if type == "error" || type == "response.failed" {
            let response = item["response"] as? [String: Any]
            if type == "response.failed" { usage(response?["usage"]) }
            throw classifyError(response?["error"] ?? item)
        }
        if type == "response.incomplete" {
            let response = item["response"] as? [String: Any]
            usage(response?["usage"])
            let reason = (response?["incomplete_details"] as? [String: Any])?["reason"] as? String
            switch reason {
            case "max_output_tokens": throw CloudIssue.outputLimit
            case "content_filter": throw CloudIssue.filtered
            case "context_length_exceeded": throw CloudIssue.contextLimit
            default: throw CloudIssue.interrupted
            }
        }
        var text: String?
        if provider == .anthropic {
            let delta = item["delta"] as? [String: Any]
            switch type {
            case "message_start":
                let message = item["message"] as? [String: Any]
                usage(message?["usage"])
            case "content_block_start":
                guard let block = item["content_block"] as? [String: Any], let kind = block["type"] as? String else { throw CloudIssue.interrupted }
                switch kind {
                case "text": text = block["text"] as? String
                case "thinking", "redacted_thinking": break
                default: throw CloudIssue.unsupportedOutput
                }
            case "content_block_delta":
                switch delta?["type"] as? String {
                case "text_delta":
                    guard let value = delta?["text"] as? String else { throw CloudIssue.interrupted }
                    text = value
                case "thinking_delta", "signature_delta": break
                default: throw CloudIssue.unsupportedOutput
                }
            case "message_delta":
                usage(item["usage"])
                if let reason = delta?["stop_reason"] as? String {
                    switch reason {
                    case "end_turn", "stop_sequence": acceptedStop = true
                    case "max_tokens": throw CloudIssue.outputLimit
                    case "model_context_window_exceeded": throw CloudIssue.contextLimit
                    case "refusal": throw CloudIssue.filtered
                    case "tool_use", "pause_turn": throw CloudIssue.unsupportedOutput
                    default: throw CloudIssue.interrupted
                    }
                }
            case "message_stop":
                guard acceptedStop else { throw CloudIssue.interrupted }
                guard visibleText else { throw CloudIssue.emptyReply }
                complete = true
            default: break
            }
        } else {
            switch type {
            case "response.output_text.delta", "response.refusal.delta":
                guard let value = item["delta"] as? String else { throw CloudIssue.interrupted }
                text = value
            case "response.output_item.added", "response.output_item.done":
                if let kind = (item["item"] as? [String: Any])?["type"] as? String,
                   !["message", "reasoning"].contains(kind) { throw CloudIssue.unsupportedOutput }
            case "response.content_part.added", "response.content_part.done":
                if let kind = (item["part"] as? [String: Any])?["type"] as? String,
                   !["output_text", "refusal"].contains(kind) { throw CloudIssue.unsupportedOutput }
            case "response.completed":
                let response = item["response"] as? [String: Any]
                usage(response?["usage"])
                guard response?["status"] as? String == "completed" else { throw CloudIssue.interrupted }
                guard visibleText else { throw CloudIssue.emptyReply }
                complete = true
            default:
                if type.contains("function_call_arguments") || type.contains("tool_call") { throw CloudIssue.unsupportedOutput }
                break
            }
        }
        textBytes += text?.utf8.count ?? 0
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { visibleText = true }
        guard textBytes <= 512 * 1024 else { throw CloudIssue.tooLarge }
        return text
    }

    /// Gemini terminal finish reason may precede the final usage-only event.
    /// Require clean EOF as well as a STOP for its single text candidate.
    mutating func endOfStream() throws {
        if let terminalIssue { throw terminalIssue }
        guard provider == .gemini, acceptedStop else { throw CloudIssue.interrupted }
        guard visibleText else { throw CloudIssue.emptyReply }
        complete = true
    }

    private mutating func consumeGemini(_ item: [String: Any]) throws -> String? {
        if let values = item["usageMetadata"] as? [String: Any] {
            if let n = count(values["promptTokenCount"]) { receipt.inputTokens = n }
            if let n = count(values["candidatesTokenCount"]) {
                // Google bills generated thought tokens as output, separate from visible candidate tokens.
                let thoughts = count(values["thoughtsTokenCount"]) ?? 0
                receipt.outputTokens = UsageRecord.token(n + thoughts)
            }
        }
        if let feedback = item["promptFeedback"] as? [String: Any],
           let block = feedback["blockReason"] as? String, block != "BLOCK_REASON_UNSPECIFIED" {
            throw CloudIssue.filtered
        }
        guard let rows = item["candidates"] else {
            guard item["usageMetadata"] is [String: Any] else { throw CloudIssue.interrupted }
            return nil
        }
        guard let candidates = rows as? [[String: Any]], candidates.count <= 1 else { throw CloudIssue.interrupted }
        if candidates.isEmpty {
            guard item["usageMetadata"] is [String: Any] else { throw CloudIssue.interrupted }
            return nil
        }
        guard !acceptedStop, let candidate = candidates.first,
              candidate["index"] == nil || (candidate["index"] as? Int) == 0 else { throw CloudIssue.interrupted }
        var text = ""
        if let content = candidate["content"] {
            guard let content = content as? [String: Any],
                  content["role"] == nil || content["role"] as? String == "model" else { throw CloudIssue.interrupted }
            if let rawParts = content["parts"] {
                guard let parts = rawParts as? [[String: Any]] else { throw CloudIssue.interrupted }
                for part in parts {
                    guard part["functionCall"] == nil, part["functionResponse"] == nil,
                          part["inlineData"] == nil, part["fileData"] == nil else { throw CloudIssue.unsupportedOutput }
                    guard let chunk = part["text"] as? String else { throw CloudIssue.interrupted }
                    if part["thought"] as? Bool != true { text += chunk }
                }
            }
        }
        if let finish = candidate["finishReason"] {
            guard let reason = finish as? String else { throw CloudIssue.interrupted }
            // Deliver any text carried by the final partial event before
            // reporting a non-success finish on the next parser call/EOF.
            switch reason {
            case "STOP": acceptedStop = true
            case "FINISH_REASON_UNSPECIFIED": break
            case "MAX_TOKENS": terminalIssue = .outputLimit
            case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY": terminalIssue = .filtered
            case "MALFORMED_FUNCTION_CALL", "UNEXPECTED_TOOL_CALL", "TOO_MANY_TOOL_CALLS": terminalIssue = .unsupportedOutput
            default: terminalIssue = .interrupted
            }
        }
        textBytes += text.utf8.count
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { visibleText = true }
        guard textBytes <= 512 * 1024 else { throw CloudIssue.tooLarge }
        if text.isEmpty, let terminalIssue { throw terminalIssue }
        return text.isEmpty ? nil : text
    }

    private func classifyError(_ raw: Any?) -> CloudIssue {
        guard let error = raw as? [String: Any] else { return .interrupted }
        let code = (error["code"] as? String) ?? (error["type"] as? String) ?? (error["status"] as? String)
        switch code {
        case "rate_limit_error", "rate_limit_exceeded", "insufficient_quota", "RESOURCE_EXHAUSTED": return .quota
        case "overloaded_error", "server_error", "service_unavailable", "UNAVAILABLE": return .overloaded
        case "context_length_exceeded", "model_context_window_exceeded": return .contextLimit
        case "content_filter", "safety_violation": return .filtered
        case "invalid_request_error", "invalid_prompt", "INVALID_ARGUMENT": return .invalid
        case "authentication_error", "permission_error", "PERMISSION_DENIED", "UNAUTHENTICATED": return .denied
        default: return .interrupted
        }
    }

    private func count(_ value: Any?) -> Int? { UsageRecord.token(value as? Int) }

    private mutating func usage(_ data: Any?) {
        guard let values = data as? [String: Any] else { return }
        if let n = count(values["input_tokens"]) { receipt.inputTokens = n }
        if let n = count(values["output_tokens"]) { receipt.outputTokens = n }
    }
}
