import Foundation
import FoundationModels

/// Text in, text out. Providers differ only in how they produce the string; the panel,
/// cancelling and the timeout are the same for all of them.
protocol AIEditEngine: Sendable {
    /// Called when the panel opens, while the user is still choosing.
    func prepare()
    /// Yields everything written so far each time there is more of it. It ends only after a
    /// complete reply; one that was cut short is an error, because it would delete the rest
    /// of the user's text.
    func edit(_ request: AIEditRequest) -> AsyncThrowingStream<String, Error>
}

extension AIEditEngine {
    func prepare() {}
}

/// Every way an edit can end without a result, in the words the panel shows.
enum AIEditError: LocalizedError, Equatable {
    case nothingSelected
    case selectionTooLong(Int)
    case selectionNotShared
    case selectionChanged
    case attachmentDropped
    case noEndpoint
    case unreachable(String)
    case server(status: Int, String)
    case noAnswer(seconds: Int)
    case cutShort
    case onlyThinking
    case emptyReply
    case declined
    case model(String)

    var errorDescription: String? {
        switch self {
        case .nothingSelected: "No text selected"
        case .selectionTooLong(let length):
            "\(length.formatted()) characters selected, the limit is \(AIEditSnapshot.limit.formatted())"
        case .selectionNotShared: "This app does not share its selection"
        case .selectionChanged: "The selection changed, so nothing was replaced"
        case .attachmentDropped: "The result would delete an image"
        case .noEndpoint: "Set the server address in HAL, AI editing"
        case .unreachable(let reason): "The server cannot be reached: \(reason)"
        case .server(let status, let message): "Server error \(status)" + (message.isEmpty ? "" : ": \(message)")
        case .noAnswer(let seconds): "No answer in \(seconds) s"
        case .cutShort: "The model stopped before the end"
        case .onlyThinking: "The model only returned its thinking. Turn thinking off on the server"
        case .emptyReply: "The model returned nothing"
        case .declined: "The model declined this text"
        case .model(let message): message
        }
    }
}

/// Picks the replacement out of a model's reply, finished or still being written.
enum AIEditReply {
    static func replacement(in reply: String) -> String {
        var text = reply[...].trimmingPrefix(while: \.isWhitespace)
        if text.hasPrefix("<think>") {
            guard let end = text.firstRange(of: "</think>") else { return "" }
            text = text[end.upperBound...].trimmingPrefix(while: \.isWhitespace)
        }
        // Some models hand the wrapping of the request back along with the text.
        if text.hasPrefix("<selected_text>") { text = text.dropFirst("<selected_text>".count) }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.hasSuffix("</selected_text>") else { return result }
        return result.dropLast("</selected_text>".count).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Apple Intelligence

/// Apple's on-device model. It writes a plain string rather than a structure, because the
/// permissive guardrails only cover those, and a text to proofread may well contain swearing.
struct AppleEditEngine: AIEditEngine {
    private static var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }

    func prepare() {
        LanguageModelSession(model: Self.model).prewarm()
    }

    func edit(_ request: AIEditRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let model = Self.model
                    if case .unavailable(let reason) = model.availability {
                        throw AIEditError.model(Self.explanation(reason))
                    }
                    let session = LanguageModelSession(model: model, instructions: request.instructions)
                    let options = GenerationOptions(samplingMode: .greedy)
                    for try await snapshot in session.streamResponse(to: request.message, options: options) {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.readable(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func explanation(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible: "This Mac cannot run Apple Intelligence"
        case .appleIntelligenceNotEnabled: "Turn on Apple Intelligence in System Settings"
        case .modelNotReady: "Apple Intelligence is still downloading"
        @unknown default: "Apple Intelligence is not available"
        }
    }

    private static func readable(_ error: Error) -> Error {
        if #available(macOS 27.0, *), let error = error as? LanguageModelError {
            return switch error {
            case .guardrailViolation, .refusal: AIEditError.declined
            case .contextSizeExceeded: AIEditError.cutShort
            default: AIEditError.model(error.localizedDescription)
            }
        }
        return switch error {
        case LanguageModelSession.GenerationError.guardrailViolation,
             LanguageModelSession.GenerationError.refusal: AIEditError.declined
        case LanguageModelSession.GenerationError.exceededContextWindowSize: AIEditError.cutShort
        case is AIEditError, is CancellationError: error
        default: AIEditError.model(error.localizedDescription)
        }
    }
}

// MARK: - A server of the user's own

/// Any server that speaks OpenAI's chat completions: mlx_lm.server, LM Studio, Ollama,
/// llama.cpp, on this Mac or on another machine.
struct OpenAICompatibleEditEngine: AIEditEngine {
    let endpoint: URL?
    /// Injectable so tests can serve recorded replies through a URLProtocol stub.
    var urlSession: URLSession = .shared

    /// No model name: several servers (mlx_lm.server among them) take it as "load this
    /// model" and would go looking for it. Which model answers is the operator's business.
    private struct Body: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        let messages: [Message]
        let temperature = 0.0
        let stream = true
        /// Left out, mlx_lm.server stops at 512, in the middle of a long Chinese paragraph.
        let max_tokens: Int
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning: String?
                let reasoning_content: String?
            }

            let delta: Delta?
            let finish_reason: String?
        }

        let choices: [Choice]
    }

    func edit(_ request: AIEditRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await stream(request) { continuation.yield($0) }
                    continuation.finish()
                } catch let error as URLError {
                    continuation.finish(throwing: error.code == .cancelled
                        ? CancellationError() : AIEditError.unreachable(error.localizedDescription))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func stream(_ edit: AIEditRequest, yield: (String) -> Void) async throws {
        guard let endpoint else { throw AIEditError.noEndpoint }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(
            messages: [.init(role: "system", content: edit.instructions),
                       .init(role: "user", content: edit.message)],
            max_tokens: max(256, 2 * edit.message.utf16.count)))

        let (bytes, response) = try await urlSession.bytes(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            var body = Data()
            for try await byte in bytes.prefix(4096) { body.append(byte) }
            throw AIEditError.server(status: status, Self.message(in: body))
        }

        var reply = ""
        var hasThought = false
        var isComplete = false
        // Server-sent events: `data:` carries a chunk, `:` starts a keep-alive comment.
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let data = line.dropFirst("data:".count).drop(while: \.isWhitespace)
            if data == "[DONE]" {
                isComplete = true
                break
            }
            guard let choice = try JSONDecoder().decode(Chunk.self, from: Data(data.utf8)).choices.first
            else { continue }
            if let content = choice.delta?.content, !content.isEmpty {
                reply += content
                yield(reply)
            } else if choice.delta?.reasoning ?? choice.delta?.reasoning_content != nil {
                hasThought = true
            }
            if choice.finish_reason == "length" { throw hasThought && reply.isEmpty ? AIEditError.onlyThinking : .cutShort }
            if choice.finish_reason != nil { isComplete = true }
        }
        guard isComplete else { throw AIEditError.cutShort }
        if reply.isEmpty { throw hasThought ? AIEditError.onlyThinking : .emptyReply }
    }

    /// The server's own words, from whichever field it keeps them in.
    private static func message(in body: Data) -> String {
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return String(text.prefix(120))
        }
        let error = json["error"] as? [String: Any]
        return [error?["message"], json["error"], json["message"], json["detail"]]
            .lazy.compactMap { $0 as? String }.first ?? String(text.prefix(120))
    }
}

/// Builds the engine for the provider selected in AI editing settings.
enum AIEditEngineFactory {
    static func active(settings: AIEditSettings) -> any AIEditEngine {
        switch settings.provider {
        case .appleOnDevice: AppleEditEngine()
        case .openAICompatible: OpenAICompatibleEditEngine(endpoint: settings.endpoint)
        }
    }
}
