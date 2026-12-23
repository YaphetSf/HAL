import XCTest

/// The server protocol against recorded streams (D28).
final class AIEditEngineTests: XCTestCase {
    private let engine: OpenAICompatibleEditEngine = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return OpenAICompatibleEditEngine(endpoint: URL(string: "http://stub/v1/chat/completions"),
                                          urlSession: URLSession(configuration: configuration))
    }()

    private func run(status: Int = 200, _ body: String, text: String = "Hi") async throws -> [String] {
        StubServer.reply = (status, body)
        var written: [String] = []
        for try await reply in engine.edit(AIEditRequest(.correct, text: text, settings: AIEditSettings())) {
            written.append(reply)
        }
        return written
    }

    private func error(status: Int = 200, _ body: String) async -> AIEditError? {
        do {
            _ = try await run(status: status, body)
            return nil
        } catch {
            return error as? AIEditError
        }
    }

    private func chunk(_ content: String, field: String = "content", finish: String? = nil) -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{\"\(field)\":\"\(content)\"},"
            + "\"finish_reason\":\(finish.map { "\"\($0)\"" } ?? "null")}]}\n\n"
    }

    func testTheReplyGrowsChunkByChunk() async throws {
        let written = try await run(": keepalive 512/900\n\n" + chunk("你") + chunk("好\\n") + chunk("!")
            + chunk("", finish: "stop") + "data: {\"choices\":[]}\n\ndata: [DONE]\n\n")
        XCTAssertEqual(written, ["你", "你好\n", "你好\n!"])
    }

    func testTheRequestCarriesTheContractAndRoomForTheWholeReply() async throws {
        let text = String(repeating: "字", count: 1500)
        _ = try await run(chunk("x", finish: "stop"), text: text)
        let body = try XCTUnwrap(StubServer.lastBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(json["model"], "several servers would go and load it")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertGreaterThan(try XCTUnwrap(json["max_tokens"] as? Int), 3000)
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages.last?["content"], AIEditRequest(.correct, text: text, settings: AIEditSettings()).message)
    }

    func testAReplyThatWasCutShortIsAnError() async {
        let atTheLimit = await error(chunk("Half a") + chunk("", finish: "length") + "data: [DONE]\n\n")
        XCTAssertEqual(atTheLimit, .cutShort)
        let dropped = await error(chunk("Half a"))
        XCTAssertEqual(dropped, .cutShort, "the connection ended without saying the reply was complete")
    }

    func testAnEmptyReplySaysWhy() async {
        let nothing = await error(chunk("", finish: "stop"))
        XCTAssertEqual(nothing, .emptyReply)
        for field in ["reasoning", "reasoning_content"] {
            let thinking = await error(chunk("Hm", field: field) + chunk("", finish: "stop"))
            XCTAssertEqual(thinking, .onlyThinking)
        }
    }

    func testServerErrorsKeepTheServersOwnWords() async {
        let bodies = [#"{"error":{"message":"模型没有加载"}}"#: "模型没有加载", #"{"error":"Not Found"}"#: "Not Found",
                      #"{"detail":"busy"}"#: "busy", "Bad gateway\n": "Bad gateway", "": ""]
        for (body, message) in bodies {
            let failure = await error(status: 500, body)
            XCTAssertEqual(failure, .server(status: 500, message))
        }
    }

    func testAMissingAddressIsReportedBeforeAnythingIsSent() async {
        do {
            let request = AIEditRequest(.correct, text: "Hi", settings: AIEditSettings())
            for try await _ in OpenAICompatibleEditEngine(endpoint: nil).edit(request) {}
            XCTFail("it has nowhere to go")
        } catch {
            XCTAssertEqual(error as? AIEditError, .noEndpoint)
        }
    }
}

/// Answers every request with the reply the test set. One test runs at a time.
private final class StubServer: URLProtocol {
    nonisolated(unsafe) static var reply = (status: 200, body: "")
    nonisolated(unsafe) static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        // URLSession turns a body into a stream on its way here.
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(contentsOf: buffer[..<count])
            }
            Self.lastBody = data
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: Self.reply.status, httpVersion: nil,
                                             headerFields: ["Content-Type": "text/event-stream"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
