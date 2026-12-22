import Foundation

enum APIError: LocalizedError {
    case noKey
    case badKey
    case http(Int, String)
    case cutOff

    var errorDescription: String? {
        switch self {
        case .noKey: "No API key yet."
        case .badKey: "\(Provider.current.name) rejected the API key."
        case .cutOff: "The answer was cut off. Press ↩ to try again."
        case .http(429, let message): message.isEmpty ? "\(Provider.current.name) is busy (too many requests). Try again in a moment." : message
        case .http(let code, let message) where code >= 500:
            "\(Provider.current.name) had a problem (HTTP \(code)). Press ↩ to try again." + (message.isEmpty ? "" : "\n" + message)
        case .http(let code, let message): message.isEmpty ? "\(Provider.current.name) returned HTTP \(code)." : message
        }
    }

    /// Whether the fix is in Settings (so the message can offer a button).
    var needsSettings: Bool {
        switch self {
        case .noKey, .badKey: true
        case .http(let code, _): code == 403
        case .cutOff: false
        }
    }

    /// Short wording for network failures instead of URLSession's long sentences.
    static func describe(_ error: Error) -> String {
        guard let url = error as? URLError else { return error.localizedDescription }
        switch url.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "You're offline. Press ↩ to try again once you're connected."
        case .timedOut:
            return "\(Provider.current.name) took too long to answer. Press ↩ to try again."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "Couldn't reach \(Provider.current.name). Press ↩ to try again."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return "Couldn't open a secure connection to \(Provider.current.name) (a VPN or proxy may be in the way)."
        default:
            return url.localizedDescription
        }
    }
}

/// Streams text from the OpenAI Responses API or the Claude Messages API, whichever the saved key belongs to.
enum APIClient {
    /// `SAYSO_API_BASE` points the app at a local mock server when testing error handling.
    private static func base(_ provider: Provider) -> String {
        ProcessInfo.processInfo.environment["SAYSO_API_BASE"]
            ?? (provider == .openai ? "https://api.openai.com" : "https://api.anthropic.com")
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        // The longest wait for the next piece of an answer; answers normally start within a second or two.
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    /// Opens the TLS connection ahead of time, so the first real request doesn't pay for the handshake.
    static func warmUp() {
        var request = URLRequest(url: URL(string: base(.current) + "/v1/models?limit=1")!)
        request.httpMethod = "HEAD"
        session.dataTask(with: request).resume()
    }

    /// (OpenAI only.) OpenAI sends requests that begin with the same text to the same machines (that is how its prompt cache
    /// works). When those machines are backed up, every request of that kind waits, for seconds, while the same
    /// request with a different beginning is answered at once. So each request starts with one of these invisible
    /// prefixes, picked at random, and a request that is slow to start gets a second try down another route.
    private static let routes = ["", "\n", "\n\n", " ", "  ", "\t", "\n\n\n", " \n"]
    /// How long to wait for the first text before trying a second route. OpenAI normally starts in about 1 s; Claude
    /// thinks first, for 1 s (English) to 2 s (French).
    private static func hedgeDelay(_ provider: Provider) -> TimeInterval { provider == .openai ? 2 : 4 }

    /// Decides which of the two tries gets to deliver: the first one that has text.
    private actor Race {
        private(set) var winner: Int?
        func claim(_ id: Int) -> Bool {
            if winner == nil { winner = id }
            return winner == id
        }
    }

    private enum Outcome { case timer, delivered, empty }
    private struct TryError: Error {
        let id: Int
        let underlying: Error
    }

    /// Errors another try can't fix.
    private static func isFinal(_ error: Error) -> Bool {
        switch error {
        case APIError.noKey, APIError.badKey: return true
        case APIError.http(let code, _): return (400..<500).contains(code) && code != 429 && code != 408
        case let url as URLError:
            return [.notConnectedToInternet, .dataNotAllowed, .cannotFindHost, .dnsLookupFailed].contains(url.code)
        default: return false
        }
    }

    /// Calls `onDelta` with each piece of text as it arrives. `emptyIsAnAnswer`: an answer with no text is a real
    /// answer (the grammar check finding nothing) rather than a reason to try again.
    static func stream(model: ModelOption, instructions: String, input: Any, emptyIsAnAnswer: Bool = false,
                       onDelta: @escaping @Sendable (String) async -> Void) async throws {
        let provider = Provider.current
        let body = requestBody(provider: provider, model: model, instructions: instructions, input: input)
        let prefixes = provider == .openai ? routes.shuffled() : ["", ""]
        let race = Race()
        let hedgeDelay = hedgeDelay(provider)

        @Sendable func attempt(_ id: Int) async throws -> Outcome {
            do {
                try await single(provider: provider, body: body, instructionsPrefix: prefixes[id]) { delta in
                    // Only one try delivers; the other stops as soon as it would have something to say.
                    guard await race.claim(id) else { throw CancellationError() }
                    await onDelta(delta)
                }
                return await race.winner == id ? .delivered : .empty
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw TryError(id: id, underlying: error)
            }
        }

        try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask { try await attempt(0) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(hedgeDelay * 1_000_000_000))
                return .timer
            }
            var launched = 1, running = 1
            var firstError: Error?
            func launchSecond(_ why: String) {
                guard launched == 1 else { return }
                launched = 2
                running += 1
                Task { @MainActor in DebugLog.write("request: second route (\(why))") }
                group.addTask { try await attempt(1) }
            }
            while let result = await group.nextResult() {
                switch result {
                case .success(.timer):
                    if !Task.isCancelled, await race.winner == nil, running > 0 { launchSecond("no text after \(hedgeDelay)s") }
                case .success(.delivered):
                    group.cancelAll()
                    return
                case .success(.empty):
                    running -= 1
                    if emptyIsAnAnswer { group.cancelAll(); return }
                    if launched == 1 { launchSecond("empty answer") } else if running == 0 { group.cancelAll(); return }
                case .failure(let error):
                    guard let failed = error as? TryError else {
                        // A try that lost the race, the timer after the answer finished, or the whole request cancelled.
                        if Task.isCancelled { throw CancellationError() }
                        continue
                    }
                    running -= 1
                    let winner = await race.winner
                    if winner != nil, winner != failed.id { continue } // the losing try failing doesn't matter
                    if winner == failed.id || isFinal(failed.underlying) {
                        group.cancelAll()
                        throw failed.underlying
                    }
                    firstError = firstError ?? failed.underlying
                    if launched == 1 {
                        launchSecond("first try failed")
                    } else if running == 0 {
                        group.cancelAll()
                        throw firstError!
                    }
                }
            }
        }
    }

    private static func requestBody(provider: Provider, model: ModelOption, instructions: String, input: Any) -> [String: Any] {
        guard provider == .anthropic else {
            return ["model": model.id, "instructions": instructions, "input": input, "stream": true, "store": false,
                    "reasoning": ["effort": model.effort]]
        }
        let messages = input as? [[String: String]] ?? [["role": "user", "content": input as? String ?? ""]]
        var body: [String: Any] = ["model": model.id, "max_tokens": 4096, "system": instructions, "messages": messages,
                                   "stream": true, "output_config": ["effort": model.effort]]
        // If a safety check declines a harmless text, the API answers with another model instead of stopping.
        if model.id.hasPrefix("claude-opus") || model.id.hasPrefix("claude-sonnet") { body["fallbacks"] = "default" }
        return body
    }

    private static func request(provider: Provider, key: String, body: [String: Any], instructionsPrefix: String) throws -> URLRequest {
        var body = body
        var request: URLRequest
        switch provider {
        case .openai:
            body["instructions"] = instructionsPrefix + (body["instructions"] as? String ?? "")
            request = URLRequest(url: URL(string: base(provider) + "/v1/responses")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            request = URLRequest(url: URL(string: base(provider) + "/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if body["fallbacks"] != nil { request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// What one streamed event means, for either API.
    private enum Event {
        case text(String), done, cutOff, failed(String), ignore
    }

    private static func parse(_ event: [String: Any], provider: Provider) -> Event {
        guard let type = event["type"] as? String else { return .ignore }
        let errorMessage = { (error: Any?) in (error as? [String: Any])?["message"] as? String ?? "The response failed." }
        switch provider {
        case .openai:
            switch type {
            case "response.output_text.delta": return (event["delta"] as? String).map(Event.text) ?? .ignore
            case "error": return .failed(errorMessage(event["error"]))
            case "response.failed": return .failed(errorMessage((event["response"] as? [String: Any])?["error"]))
            case "response.refusal.done": return .failed("OpenAI declined to answer this text.")
            case "response.completed": return .done
            case "response.incomplete": return .cutOff
            default: return .ignore
            }
        case .anthropic:
            switch type {
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta" else { return .ignore }
                return (delta["text"] as? String).map(Event.text) ?? .ignore
            case "message_delta":
                switch (event["delta"] as? [String: Any])?["stop_reason"] as? String {
                case "max_tokens": return .cutOff
                case "refusal": return .failed("Claude declined to answer this text.")
                default: return .ignore
                }
            case "message_stop": return .done
            case "error": return .failed(errorMessage(event["error"]))
            default: return .ignore
            }
        }
    }

    /// One request. `onDelta` may throw to stop it.
    private static func single(provider: Provider, body: [String: Any], instructionsPrefix: String,
                               onDelta: @escaping @Sendable (String) async throws -> Void) async throws {
        // `SAYSO_API_KEY` (tests only) skips the Keychain.
        let testKey = ProcessInfo.processInfo.environment["SAYSO_API_KEY"]
        guard let key = testKey.map({ $0.isEmpty ? nil : $0 }) ?? Keychain.readKey(provider) else { throw APIError.noKey }
        let request = try request(provider: provider, key: key, body: body, instructionsPrefix: instructionsPrefix)

        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var raw = ""
            for try await line in bytes.lines { raw += line }
            if status == 401 { throw APIError.badKey }
            let message = ((try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any])
                .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
            throw APIError.http(status, message ?? "")
        }
        var received = false, completed = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:"),
                  let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
            else { continue }
            switch parse(event, provider: provider) {
            case .text(let delta):
                received = true
                try await onDelta(delta)
            case .failed(let message):
                throw APIError.http(status, message)
            case .done:
                completed = true
            case .cutOff:
                completed = true
                if !received { throw APIError.http(status, "The answer was cut off before any text arrived.") }
            case .ignore:
                break
            }
        }
        try Task.checkCancellation()
        if !completed { throw APIError.cutOff }
    }
}
