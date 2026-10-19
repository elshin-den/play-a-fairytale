import Foundation

// These doubles replace only credentials and the HTTP boundary. The upload,
// prompt, validation, decoding and request orchestration are production code.
enum PersonalKeyStore {
    static var key: String? = "offline-test-key-not-a-real-credential"
    static func load() -> String? { key }
}

enum StoryAIError: String, Error {
    case missingKey, network, unauthorized, unsupportedRegion, forbidden, limited
}

enum StoryTransportError: String, Error {
    case timedOut, interrupted, invalidResponse
}

final class StoryBackgroundTransport {
    struct Sent {
        let request: URLRequest
        let body: Data
        let id: String
    }
    enum Mode { case response(Data, Int), responseAfterCancellation(Data, Int), failed, cancelled, transportError(StoryTransportError) }
    static let shared = StoryBackgroundTransport()
    var mode = Mode.response(Data(#"{"text":"Готово."}"#.utf8), 200)
    var sent: [Sent] = []
    var discarded: [String] = []

    func send(_ request: URLRequest, body: Data, id: String) async throws -> (Data, Int) {
        sent.append(Sent(request: request, body: body, id: id))
        switch mode {
        case .response(let data, let status): return (data, status)
        case .responseAfterCancellation(let data, let status):
            withUnsafeCurrentTask { $0?.cancel() }
            return (data, status)
        case .failed: throw NSError(domain: "OfflineTransport", code: 1)
        case .cancelled: throw CancellationError()
        case .transportError(let error): throw error
        }
    }
    func discard(_ id: String) { discarded.append(id) }
}

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
struct StoryTranscriptionChecks {
    private static var assertionCount = 0

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        assertionCount += 1
        guard condition() else { throw CheckFailure(description: message) }
    }

    private static func errorName(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let error = error as? StoryAIError { return error.rawValue }
        if let error = error as? StoryTransportError { return "transport:" + error.rawValue }
        guard let error = error as? StoryTranscription.Failure else { return "unexpected" }
        switch error {
        case .missingFile: return "missingFile"
        case .tooLarge: return "tooLarge"
        case .empty: return "empty"
        case .invalidResponse: return "invalidResponse"
        case .invalidAudio: return "invalidAudio"
        case .unavailable: return "unavailable"
        case .server(let code): return "server:\(code)"
        }
    }

    private static func expectError<T>(_ expected: String, _ message: String, operation: () throws -> T) throws {
        do { _ = try operation() }
        catch {
            try check(errorName(error) == expected, "\(message): expected \(expected), got \(errorName(error))")
            return
        }
        throw CheckFailure(description: "\(message): expected an error")
    }

    private static func expectAsyncError<T>(_ expected: String, _ message: String, operation: () async throws -> T) async throws {
        do { _ = try await operation() }
        catch {
            try check(errorName(error) == expected, "\(message): expected \(expected), got \(errorName(error))")
            return
        }
        throw CheckFailure(description: "\(message): expected an error")
    }

    private static func envelope(_ text: String, languages: [[String: String]]? = nil) throws -> Data {
        var object: [String: Any] = ["text": text]
        if let languages { object["languages"] = languages }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private static func checkUpload(fileURL: URL, originalAudio: Data) throws {
        let boundary = "OfflineSpeechBoundary"
        let upload = try StoryTranscription.makeUpload(fileURL: fileURL, context: "Эльза, Супер Кот и живая гусеница", boundary: boundary)
        try check(upload.contentType == "multipart/form-data; boundary=\(boundary)", "Multipart Content-Type includes its actual boundary")

        let fileHeader = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"answer.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8)
        guard let filePart = upload.body.range(of: fileHeader) else {
            throw CheckFailure(description: "The m4a file part uses audio/mp4 and a complete multipart header")
        }
        let suffix = Data("\r\n--\(boundary)--\r\n".utf8)
        try check(upload.body.suffix(suffix.count) == suffix, "Multipart has a closing boundary")
        let audioRange = filePart.upperBound..<(upload.body.count - suffix.count)
        try check(upload.body.subdata(in: audioRange) == originalAudio, "Upload includes every binary audio byte without truncating or text conversion")

        let headerText = String(decoding: upload.body.prefix(filePart.lowerBound), as: UTF8.self)
        try check(headerText.contains("name=\"model\"\r\n\r\n\(StoryTranscription.model)\r\n"), "Configured model is sent")
        try check(headerText.contains("name=\"response_format\"\r\n\r\njson\r\n"), "JSON transcription is requested")
        try check(headerText.contains("name=\"languages[]\"\r\n\r\nru\r\n"), "Plural languages[] contains Russian hint")
        try check(!headerText.contains("name=\"language\""), "Singular language parameter is absent")
        try check(headerText.contains("Эльза, Супер Кот и живая гусеница"), "Name context is included as UTF-8")
    }

    private static func checkPrompt() throws {
        let expectedContext = String(repeating: "я", count: 1500)
        let prompt = StoryTranscription.prompt(context: " \n" + expectedContext + "СЛИШКОМ_ДЛИННЫЙ_ХВОСТ" + "\n ")
        try check(prompt.hasSuffix("Контекст игры: " + expectedContext), "Context is trimmed and limited to 1500 characters")
        try check(!prompt.contains("СЛИШКОМ_ДЛИННЫЙ_ХВОСТ"), "Long context tail is not transmitted")
        try check(prompt.count < 3000, "Prompt remains finite for arbitrarily long input")
        let blankPrompt = StoryTranscription.prompt(context: " \n\t ")
        try check(blankPrompt.hasSuffix("Контекст игры: "), "Whitespace-only context is accepted without fabricated names")
    }

    private static func checkDecode() throws {
        let spoken = "Нет, это живая гусеница!\n\nЕё зовут Луна. Мы не построили мост — нашли лодку.\nСупер Кот спросил: «Поплывём?»"
        let decoded = try StoryTranscription.decode(envelope("  \n" + spoken + "\n ", languages: [["code": "ru"]]), status: 200)
        try check(decoded == spoken, "Punctuation, negations, quotes and paragraph boundaries survive verbatim")
        try check(tryDecodeText(spoken) == spoken, "An API response without optional language metadata still preserves the transcript")

        let invalidCases: [(Data, Int, String)] = [
            (try envelope(""), 200, "empty"),
            (try envelope(" \n\t "), 200, "empty"),
            (try envelope("Похоже на галлюцинацию.", languages: []), 200, "empty"),
            (Data("{}".utf8), 200, "invalidResponse"),
            (Data(#"{"text":42}"#.utf8), 200, "invalidResponse"),
            (Data(#"{"text":"Обрезанный JSON""#.utf8), 200, "invalidResponse"),
            (Data(#"{"error":{"message":"Something failed"}}"#.utf8), 200, "invalidResponse"),
            (Data(), 204, "invalidResponse"),
            (Data("{}".utf8), 400, "invalidAudio"),
            (Data("{}".utf8), 413, "invalidAudio"),
            (Data("{}".utf8), 415, "invalidAudio"),
            (Data("{}".utf8), 422, "invalidAudio"),
            (Data("{}".utf8), 401, "unauthorized"),
            (Data(#"{"error":{"code":"unsupported_country_region_territory"}}"#.utf8), 403, "unsupportedRegion"),
            (Data("{}".utf8), 403, "forbidden"),
            (Data("{}".utf8), 404, "unavailable"),
            (Data("{}".utf8), 429, "limited"),
            (Data("{}".utf8), 503, "server:503")
        ]
        for (index, entry) in invalidCases.enumerated() {
            let (data, status, expectedError) = entry
            var previousAnswer = spoken
            try expectError(expectedError, "Invalid response case \(index)") {
                previousAnswer = try StoryTranscription.decode(data, status: status)
            }
            try check(previousAnswer == spoken, "Invalid response case \(index) cannot replace the previous answer")
        }
    }

    private static func tryDecodeText(_ text: String) -> String? {
        try? StoryTranscription.decode(envelope(text), status: 200)
    }

    private static func checkFiles(root: URL) throws {
        let missing = root.appendingPathComponent("missing.m4a")
        try expectError("missingFile", "Missing audio") { try StoryTranscription.makeUpload(fileURL: missing, context: "") }
        let empty = root.appendingPathComponent("empty.m4a")
        try Data().write(to: empty)
        try expectError("empty", "Empty audio") { try StoryTranscription.makeUpload(fileURL: empty, context: "") }
        let oversized = root.appendingPathComponent("oversized.m4a")
        try Data().write(to: oversized)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(StoryTranscription.maxFileBytes + 1))
        try handle.close()
        try expectError("tooLarge", "Oversized audio is rejected before upload") { try StoryTranscription.makeUpload(fileURL: oversized, context: "") }
        try expectError("missingFile", "A directory is not audio") { try StoryTranscription.makeUpload(fileURL: root, context: "") }
    }

    private static func checkTransport(fileURL: URL) async throws {
        let transport = StoryBackgroundTransport.shared
        transport.sent = []
        transport.discarded = []
        let operation = UUID(uuidString: "10000000-0000-0000-0000-000000000123")!
        let transcript = "Гусеница живая. Мы нашли лодку!\nА потом позвали Эльзу."
        transport.mode = .response(try envelope(transcript, languages: [["code": "ru"]]), 200)
        let first = try await StoryTranscription.transcribe(fileURL: fileURL, operationID: operation, context: "Луна")
        let second = try await StoryTranscription.transcribe(fileURL: fileURL, operationID: operation, context: "Луна")
        try check(first == transcript && second == transcript, "Full transcript returns through the real service orchestration")
        try check(transport.sent.count == 2, "Both service calls reach the transport boundary")
        try check(Set(transport.sent.map(\.id)) == ["speech-" + operation.uuidString], "Resume uses a stable, speech-prefixed operation ID")
        try check(transport.discarded.isEmpty, "Service never acknowledges a transcript before caller persistence")
        guard let sent = transport.sent.first else { throw CheckFailure(description: "No captured request") }
        try check(sent.request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions", "Transcription endpoint is correct")
        try check(sent.request.httpMethod == "POST", "Audio is posted")
        try check(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer " + (PersonalKeyStore.key ?? ""), "Key is passed only in the Authorization header")
        try check(sent.request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=Speech-") == true, "Request Content-Type identifies multipart body")
        StoryTranscription.acknowledge(operationID: operation)
        try check(transport.discarded == ["speech-" + operation.uuidString], "Acknowledgement retires the exact transport receipt")

        transport.mode = .failed
        try await expectAsyncError("network", "Network error is surfaced without a replacement transcript") {
            try await StoryTranscription.transcribe(fileURL: fileURL, operationID: UUID(), context: "")
        }
        for error in [StoryTransportError.timedOut, .interrupted, .invalidResponse] {
            transport.mode = .transportError(error)
            var previousAnswer = transcript
            try await expectAsyncError("transport:" + error.rawValue, "Typed transport error reaches the caller") {
                previousAnswer = try await StoryTranscription.transcribe(fileURL: fileURL, operationID: UUID(), context: "")
            }
            try check(previousAnswer == transcript, "Transport failure leaves the accepted answer intact")
        }
        transport.mode = .cancelled
        try await expectAsyncError("cancelled", "Cancellation remains cancellation") {
            try await StoryTranscription.transcribe(fileURL: fileURL, operationID: UUID(), context: "")
        }
        transport.mode = .responseAfterCancellation(try envelope("Поздний результат старой записи."), 200)
        let postNetworkCancellation = Task {
            try await StoryTranscription.transcribe(fileURL: fileURL, operationID: UUID(), context: "")
        }
        try await expectAsyncError("cancelled", "A response arriving after task cancellation cannot become a successful transcript") {
            try await postNetworkCancellation.value
        }
        try check(!Task.isCancelled, "Cancellation regression is isolated from the test runner")
        let sentBeforeMissingKey = transport.sent.count
        PersonalKeyStore.key = nil
        defer { PersonalKeyStore.key = "offline-test-key-not-a-real-credential" }
        try await expectAsyncError("missingKey", "Missing key prevents an upload") {
            try await StoryTranscription.transcribe(fileURL: fileURL, operationID: UUID(), context: "")
        }
        try check(transport.sent.count == sentBeforeMissingKey, "No request is sent without a key")
        try check(transport.discarded.count == 1, "Errors do not acknowledge or discard saved recordings")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StoryTranscriptionChecks-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("recording.m4a")
        // Deliberately includes zeros, invalid UTF-8, CR/LF and a distinctive tail.
        var audio = Data((0..<65_539).map { UInt8($0 % 251) })
        audio.append(Data("\r\nTHE_COMPLETE_AUDIO_TAIL\r\n".utf8))
        try audio.write(to: fileURL)
        try checkUpload(fileURL: fileURL, originalAudio: audio)
        try checkPrompt()
        try checkDecode()
        try checkFiles(root: root)
        try await checkTransport(fileURL: fileURL)
        print("PASS: \(assertionCount) offline transcription checks; no API, real credentials or phone used.")
    }
}
