import Foundation

/// Recorded speech is transcribed directly from the complete audio file. The
/// context helps with names; it must never become replacement spoken content.
enum StoryTranscription {
    static let model = "gpt-transcribe"
    static let maxFileBytes = 24_000_000

    struct Upload {
        let body: Data
        let contentType: String
    }

    enum Failure: LocalizedError {
        case missingFile, tooLarge, empty, invalidResponse, invalidAudio, unavailable, server(Int)
        var errorDescription: String? {
            switch self {
            case .missingFile: return "Не удалось прочитать аудиозапись. Предыдущий текст сохранён."
            case .tooLarge: return "Запись слишком большая для распознавания (больше 24 МБ). Она сохранена для прослушивания. Запишите ответ короче или дополните его несколькими отдельными записями."
            case .empty: return "В записи не удалось уверенно распознать речь. Прослушайте её и попробуйте снова. Предыдущий ответ сохранён."
            case .invalidResponse: return "Сервис не вернул полную расшифровку. Запись сохранена — можно повторить распознавание."
            case .invalidAudio: return "Сервис не смог обработать аудиозапись. Она сохранена: попробуйте ещё раз или запишите ответ заново."
            case .unavailable: return "Модель распознавания сейчас недоступна для этого API-ключа. Запись сохранена. Проверьте доступ к модели и повторите."
            case .server(let code): return "Не удалось распознать запись (ошибка сервиса \(code)). Запись и прежний ответ сохранены."
            }
        }
    }

    static func transcribe(fileURL: URL, operationID: UUID, context: String) async throws -> String {
        guard let key = PersonalKeyStore.load() else { throw StoryAIError.missingKey }
        let upload = try await Task.detached(priority: .userInitiated) {
            try makeUpload(fileURL: fileURL, context: context)
        }.value
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue(upload.contentType, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 180
        let data: Data
        let status: Int
        do {
            (data, status) = try await StoryBackgroundTransport.shared.send(request, body: upload.body, id: transportID(operationID))
        } catch is CancellationError { throw CancellationError() }
        catch let error as StoryTransportError { throw error }
        catch { throw StoryAIError.network }
        try Task.checkCancellation()
        return try decode(data, status: status)
    }

    /// The caller must persist each successful transcript before retiring its
    /// transport receipt; interrupted transcription then resumes without reupload.
    static func acknowledge(operationID: UUID) {
        StoryBackgroundTransport.shared.discard(transportID(operationID))
    }

    private static func transportID(_ id: UUID) -> String { "speech-" + id.uuidString }

    static func makeUpload(fileURL: URL, context: String, boundary: String = "Speech-" + UUID().uuidString) throws -> Upload {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path) }
        catch { throw Failure.missingFile }
        guard let size = (attributes[.size] as? NSNumber)?.intValue, size > 0 else { throw Failure.empty }
        guard size <= maxFileBytes else { throw Failure.tooLarge }
        let audio: Data
        do { audio = try Data(contentsOf: fileURL, options: .mappedIfSafe) }
        catch { throw Failure.missingFile }
        guard !audio.isEmpty else { throw Failure.empty }
        guard audio.count <= maxFileBytes else { throw Failure.tooLarge }
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        // gpt-transcribe uses plural language hints; do not also send `language`.
        field("languages[]", "ru")
        field("prompt", prompt(context: context))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"answer.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return Upload(body: body, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    static func prompt(context: String) -> String {
        let hints = context.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        Русская речь взрослого и ребёнка во время сказочной игры. Нужна полная точная расшифровка всех слышимых слов, в том числе детских имён, названий героев, отрицаний, уточнений и поправок. Сохраняй порядок и смысл сказанного. Расставляй точки, запятые, вопросительные и восклицательные знаки по интонации, начинай предложения с прописной буквы. Не пересказывай, не сокращай и не сочиняй продолжение. При сомнении не подменяй необычное имя более знакомым. Контекст ниже помогает узнавать слова, но нельзя добавлять из него то, что не произнесено.
        Контекст игры: \(String(hints.prefix(1500)))
        """
    }

    static func decode(_ data: Data, status: Int) throws -> String {
        switch status {
        case 200..<300: break
        case 400, 413, 415, 422: throw Failure.invalidAudio
        case 401: throw StoryAIError.unauthorized
        case 403:
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let apiError = object?["error"] as? [String: Any]
            if apiError?["code"] as? String == "unsupported_country_region_territory" { throw StoryAIError.unsupportedRegion }
            throw StoryAIError.forbidden
        case 404: throw Failure.unavailable
        case 429: throw StoryAIError.limited
        default: throw Failure.server(status)
        }
        struct Envelope: Decodable {
            let text: String
            let languages: [Language]?
            struct Language: Decodable { let code: String }
        }
        guard let response = try? JSONDecoder().decode(Envelope.self, from: data) else { throw Failure.invalidResponse }
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, response.languages?.isEmpty != true else { throw Failure.empty }
        // Preserve the recognizer's punctuation and paragraph boundaries verbatim.
        return text
    }
}
