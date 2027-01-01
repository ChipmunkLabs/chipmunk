import AppKit
import Network

/// One short-lived browser callback, bound to IPv4 loopback before opening
/// the browser. A second sign-in cannot take over an active callback.
@MainActor
final class PluginSignIn {
    nonisolated static let redirect = "http://127.0.0.1:53682/"
    private let listener: NWListener
    struct Grant { let code: String; let clientID: String? }
    private var pending: CheckedContinuation<Grant, Error>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var deadline: Task<Void, Never>?
    private var opened = false

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        listener = try NWListener(using: parameters, on: 53682)
    }

    static func code(for url: URL, state: String) async throws -> String {
        try await grant(for: url, state: state).code
    }

    static func grant(for url: URL, state: String) async throws -> Grant {
        guard let callback = try? PluginSignIn() else { throw unavailable }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                callback.pending = continuation
                callback.listen(url, state: state)
            }
        } onCancel: {
            Task { @MainActor in callback.finish(.failure(CancellationError())) }
        }
    }

    private static let unavailable = PluginIssue("Couldn’t start sign-in on this Mac. Close any other sign-in window and try again.")

    private func listen(_ url: URL, state: String) {
        listener.stateUpdateHandler = { [weak self] status in
            Task { @MainActor in
                guard let self, self.pending != nil else { return }
                switch status {
                case .ready where !self.opened:
                    self.opened = true
                    if !NSWorkspace.shared.open(url) {
                        self.finish(.failure(PluginIssue("Couldn’t open your browser.")))
                    }
                case .failed, .waiting:
                    self.finish(.failure(Self.unavailable))
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [connection] in
                guard let self, self.pending != nil, self.connections.count < 4,
                      case let .hostPort(.ipv4(address), _) = connection.endpoint,
                      address.rawValue == IPv4Address.loopback.rawValue
                else { connection.cancel(); return }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: .main)
                self.receive(connection, state: state, header: Data())
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
                    guard let connection else { return }
                    self?.connections[ObjectIdentifier(connection)] = nil
                    connection.cancel()
                }
            }
        }
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 180_000_000_000) } catch { return }
            self?.finish(.failure(PluginIssue("Sign-in timed out. Try again.")))
        }
        listener.start(queue: .main)
    }

    private func receive(_ connection: NWConnection, state: String, header: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.pending != nil else { connection.cancel(); return }
                var bytes = header
                if let data { bytes.append(data) }
                guard bytes.count <= 16_384, error == nil else {
                    self.connections[ObjectIdentifier(connection)] = nil
                    connection.cancel()
                    return
                }
                if !done, bytes.range(of: Data("\r\n\r\n".utf8)) == nil {
                    self.receive(connection, state: state, header: bytes)
                    return
                }
                self.connections[ObjectIdentifier(connection)] = nil
                guard let result = Self.parse(bytes, state: state) else {
                    connection.cancel()
                    return
                }
                let body = "Return to Chipmunk to finish signing in. You can close this window."
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                self.finish(result)
            }
        }
    }

    static func parse(_ bytes: Data, state: String) -> Result<Grant, Error>? {
        // A local OAuth redirect is one complete, small, ordinary HTTP GET.
        // Preserve exact bytes instead of replacement decoding or lenient
        // request-line splitting. Ignore malformed callbacks without
        // consuming the active random state/PKCE handoff.
        let terminator = Data("\r\n\r\n".utf8)
        guard (1...16_384).contains(bytes.count),
              let end=bytes.range(of:terminator),end.upperBound==bytes.endIndex,
              bytes.allSatisfy({ [9,10,13].contains($0) || (32...126).contains($0) }),
              let frame=String(data:bytes[..<end.lowerBound],encoding:.utf8) else{return nil}
        let lines=frame.components(separatedBy:"\r\n")
        guard let line=lines.first,!line.isEmpty else{return nil}
        let parts=line.split(separator:" ",omittingEmptySubsequences:false)
        guard parts.count==3,parts[0]=="GET",["HTTP/1.0","HTTP/1.1"].contains(parts[2]),
              parts[1].hasPrefix("/?"),parts[1].utf8.allSatisfy({(33...126).contains($0) && $0 != 35 && $0 != 92}) else{return nil}
        let target=String(parts[1]),rawQuery=String(target.dropFirst(2))
        guard !rawQuery.isEmpty else{return nil}
        let queryBytes=Array(rawQuery.utf8)
        func hex(_ byte:UInt8)->Bool{(48...57).contains(byte)||(65...70).contains(byte)||(97...102).contains(byte)}
        for index in queryBytes.indices where queryBytes[index]==37 {
            guard index+2<queryBytes.count,hex(queryBytes[index+1]),hex(queryBytes[index+2]) else{return nil}
        }
        guard let components=URLComponents(string:target),components.scheme==nil,components.host==nil,
              components.user==nil,components.password==nil,components.port==nil,components.fragment==nil,
              components.percentEncodedPath=="/",components.percentEncodedQuery==rawQuery,
              let query=components.queryItems else{return nil}

        // A unique exact Host and no request body or transfer framing.
        // Reject obsolete folded/invalid header lines and bare CR/LF.
        let punctuation=Set("!#$%&'*+-.^_`|~".utf8)
        var headers:[String:[String]]=[:]
        for header in lines.dropFirst(){
            guard let colon=header.firstIndex(of:":"),colon != header.startIndex else{return nil}
            let name=header[..<colon]
            guard name.utf8.allSatisfy({(65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||punctuation.contains($0)}) else{return nil}
            let raw=header[header.index(after:colon)...]
            guard raw.utf8.allSatisfy({$0==9 || (32...126).contains($0)}) else{return nil}
            headers[name.lowercased(),default:[]].append(raw.trimmingCharacters(in:CharacterSet(charactersIn:" \t")))
        }
        guard headers["host"]==["127.0.0.1:53682"],headers["transfer-encoding"]==nil,
              headers["content-length"]==nil || headers["content-length"]==["0"] else{return nil}

        // Known OAuth response fields are singular decoded values. Never
        // reconstruct an ambiguous code or adopt an unsolicited client.
        func visible(_ text:String,maximum:Int)->Bool {
            (1...maximum).contains(text.utf8.count) && text.utf8.allSatisfy({(32...126).contains($0)})
        }
        guard query.count<=128,query.allSatisfy({item in
            guard visible(item.name,maximum:128),let value=item.value else{return false}
            return !value.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl})
        }) else{return nil}
        let states=query.filter{$0.name=="state"}, codes=query.filter{$0.name=="code"},
            errors=query.filter{$0.name=="error"},clients=query.filter{$0.name=="client_id"}
        guard states.count==1,let received=states.first?.value,visible(received,maximum:1024),
              received.utf8.elementsEqual(state.utf8),codes.count<=1,errors.count<=1,clients.count<=1 else{return nil}
        var clientID:String?
        if let item=clients.first {
            guard let value=item.value,visible(value,maximum:512) else{return nil}
            clientID=value
        }
        if let error=errors.first {
            guard codes.isEmpty,let value=error.value,visible(value,maximum:256) else{return nil}
            return .failure(PluginIssue("Sign-in was declined. Check the app’s access settings and try again."))
        }
        guard codes.count==1,let code=codes.first?.value,visible(code,maximum:8192) else{return nil}
        return .success(Grant(code:code,clientID:clientID))
    }

    private func finish(_ result: Result<Grant, Error>) {
        guard let pending else { return }
        self.pending = nil
        deadline?.cancel()
        listener.cancel()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        pending.resume(with: result)
    }
}
