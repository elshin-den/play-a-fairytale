import Foundation

// Only platform and external boundaries are doubled. Parsing, prompts,
// request construction and StoryPlan decoding execute production code.
enum PersonalKeyStore {
    static var key: String? = "offline-placeholder-not-a-credential"
    static func load() -> String? { key }
}
final class UIImage {
    static var mascotData: Data? = Data("offline-fox-reference".utf8)
    static var loadedNames: [String] = []
    // Explicit decoder outcomes model UIKit independently of the service's
    // JSON/base64 parsing; unregistered bytes are not an image.
    static var decodedSizes: [Data: CGSize] = [:]
    static var decodedInputs: [Data] = []
    private let bytes: Data
    let size: CGSize
    init?(named: String) {
        Self.loadedNames.append(named)
        guard named == "Mascot", let data = Self.mascotData else { return nil }
        bytes = data
        size = CGSize(width: 64, height: 64)
    }
    init?(data: Data) {
        Self.decodedInputs.append(data)
        guard let dimensions = Self.decodedSizes[data] else { return nil }
        bytes = data
        size = dimensions
    }
    func jpegData(compressionQuality: Double) -> Data? { bytes }
}
enum StoryPhotoStorage {
    static var files: [String: Data] = [:]
    static var reads: [String] = []
    static func data(filename: String) -> Data? {
        reads.append(filename)
        return files[filename]
    }
}
enum GenerationRequestContext {
    static var operationID: String?
    static var attemptStartedAt: Date?
}
enum StoryTransportError: Error { case interrupted, timedOut, invalidResponse }
final class StoryBackgroundTransport {
    struct Sent { let request: URLRequest; let body: Data; let id: String }
    enum Mode { case response(Data, Int), failure(Error), responseAfterCancellation(Data) }
    static let shared = StoryBackgroundTransport()
    var mode: Mode = .response(Data(), 200)
    var sent: [Sent] = []
    var cached: [String: Data] = [:]
    func cachedResponse(id: String) async -> Data? { cached[id] }
    func send(_ request: URLRequest, body: Data, id: String) async throws -> (Data, Int) {
        sent.append(Sent(request: request, body: body, id: id))
        switch mode {
        case .response(let data, let status): return (data, status)
        case .failure(let error): throw error
        case .responseAfterCancellation(let data):
            withUnsafeCurrentTask { $0?.cancel() }
            return (data, 200)
        }
    }
}
private struct CheckFailure: Error, CustomStringConvertible { let description: String }

private actor PollReplies {
    enum Reply { case result(Data, Int), failure(Error) }
    var replies: [Reply]
    var requests: [URLRequest] = []
    init(_ replies: [Reply]) { self.replies = replies }
    func fetch(_ request: URLRequest) throws -> (Data, Int) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.unknown) }
        switch replies.removeFirst() {
        case .result(let data, let status): return (data, status)
        case .failure(let error): throw error
        }
    }
    func history() -> [URLRequest] { requests }
}
private actor HeldPoll {
    var pending: CheckedContinuation<(Data, Int), Error>?
    func fetch(_ request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { pending = $0 }
    }
    func isWaiting() -> Bool { pending != nil }
    func complete(_ data: Data) { pending?.resume(returning: (data, 200)); pending = nil }
}

private final class TestWallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date = Date()) { self.value = value }
    func read() -> Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value = value.addingTimeInterval(seconds); lock.unlock() }
}
private final class NeverAnswerProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var started = 0
    private static var stopped = 0
    static func counts() -> (Int, Int) { lock.lock(); defer { lock.unlock() }; return (started, stopped) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.lock(); Self.started += 1; Self.lock.unlock() }
    override func stopLoading() { Self.lock.lock(); Self.stopped += 1; Self.lock.unlock() }
}

@main
struct StoryResponseChecks {
    private static var assertions = 0
    private static let idea = "Эльза, её брат Тим и настоящая живая гусеница Луна ищут пропавшую лодку. Не делали бумажных фигурок."
    private static let familyIdea = "На фото слева Ася, рядом её папа Нил, справа мама Зоя. Мы втроём отправляемся искать колокол вместе с феей Искоркой."
    private static let legacyCastMarker = "LEGACY_DUPLICATED_CAST_MUST_NOT_REACH_NEW_REQUESTS"
    private static func member(_ id: String, _ name: String, aliases: [String] = [], kind: String = "fictional", photoIndex: Int? = nil, photoRef: String? = nil, appearance: String) -> [String: Any] {
        ["id": id, "name": name, "aliases": aliases, "kind": kind,
         "photoIndex": photoIndex.map { $0 as Any } ?? NSNull(),
         "photoRef": photoRef.map { $0 as Any } ?? NSNull(),
         "visualDescription": appearance]
    }
    private static var familyRoster: [[String: Any]] {
        [member("child-1", "Ася", aliases: ["Асю", "дочка"], kind: "participant", photoIndex: 1, photoRef: "left", appearance: "CAST_CHILD_ROUND_GLASSES"),
         member("adult-1", "Нил", aliases: ["папа"], kind: "participant", photoIndex: 2, photoRef: "center", appearance: "CAST_ADULT_CURLY_HAIR"),
         member("adult-2", "Зоя", aliases: ["мама"], kind: "participant", photoIndex: 3, photoRef: "right", appearance: "CAST_ADULT_SHORT_HAIR"),
         member("fairy-1", "Фея Искорка", aliases: ["Искорка"], appearance: "CAST_FAIRY_YELLOW_WINGS")]
    }
    private static var familyPlan: [String: Any] {
        var result = plan
        result["castRoster"] = familyRoster
        result["userFacts"] = [familyIdea]
        return result
    }
    private static var plan: [String: Any] {
        let route: [String: Any] = ["label": "Поговорить со стражем", "findNarration": "Страж спросил: «Кто там?»\nТим ответил.", "findTask": "Придумайте пароль вместе.", "searchScene": "A guard listens at a woodland gate."]
        return ["title": "Лодка за туманом", "introduction": "Луна прошептала: «Пора в путь!»\n\nЭльза позвала Тима.", "parentHint": "Сыграйте стража.", "openingScene": "The team meets beside a river.", "castRoster": [member("elsa", "Эльза", appearance: "CAST_ELSA_BLUE_COAT"), member("tim", "Тим", appearance: "CAST_TIM_GREEN_SCARF"), member("luna", "Луна", appearance: "CAST_LUNA_LIVING_CATERPILLAR")], "storyGoal": "Найти лодку", "gentleObstacle": "Туман", "returningDetail": "Звон колокольчика", "storyBible": "Вместе ищут лодку.", "userFacts": [idea], "routeA": route, "routeB": route, "dynamicActivities": true]
    }
    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        assertions += 1
        guard value() else { throw CheckFailure(description: message) }
    }
    private static func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private static func text(_ value: String) -> [String: String] { ["type": "output_text", "text": value] }
    private static func envelope(_ chunks: [String], status: String = "completed") throws -> Data {
        try json(["status": status, "output": [["type": "reasoning"], ["type": "message", "content": chunks.map(text)]]])
    }
    private static func label(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let error = error as? StoryTransportError { return String(describing: error) }
        if let error = error as? StoryAIError { return String(describing: error) }
        return "unexpected"
    }
    private static func expectError(_ expected: String, _ message: String, operation: () async throws -> Void) async throws {
        do { try await operation() }
        catch {
            try check(label(error) == expected, "\(message): expected \(expected), got \(label(error))")
            return
        }
        throw CheckFailure(description: "\(message): expected an error")
    }
    private static func create() async throws -> StoryPlan {
        try await StoryAI.createPlan(previousStories: [], idea: idea, mascotStory: false)
    }
    private static func inputText(_ payload: [String: Any]) throws -> String {
        if let input = payload["input"] as? String { return input }
        if let messages = payload["input"] as? [[String: Any]],
           let content = messages.first?["content"] as? [[String: Any]],
           let text = content.first(where: { $0["type"] as? String == "input_text" })?["text"] as? String {
            return text
        }
        throw CheckFailure(description: "Missing request text")
    }
    private static func checkCanonicalCast(in text: String, roster: [[String: Any]], label: String) throws {
        for member in roster {
            let appearance = member["visualDescription"] as! String
            try check(text.components(separatedBy: appearance).count == 2, "\(label): each canonical member has exactly one appearance entry")
            try check(text.contains(member["name"] as! String), "\(label): canonical member name survives")
        }
        try check(!text.contains(legacyCastMarker), "\(label): canonical roster replaces legacy duplicated visualCharacter")
    }

    private static func checkPlanAndPayload() async throws -> StoryPlan {
        let encoded = String(decoding: try json(plan), as: UTF8.self)
        // Deliberately split inside a JSON string: inserting separators or taking
        // just the first output_text must fail rather than pass this regression.
        let split = encoded.index(encoded.startIndex, offsetBy: 37)
        let pieces = [String(encoded[..<split]), String(encoded[split...])]
        StoryBackgroundTransport.shared.mode = .response(try envelope(pieces), 200)
        GenerationRequestContext.operationID = "saved-job-plan"
        let result = try await create()
        GenerationRequestContext.operationID = nil
        try check(result.title == plan["title"] as? String, "Plan decodes all text chunks")
        try check(result.introduction == plan["introduction"] as? String, "Dialogue and paragraph breaks preserved")
        try check(result.userFacts == [idea], "Full named family facts survive plan decoding")
        guard let sent = StoryBackgroundTransport.shared.sent.last,
              let payload = try JSONSerialization.jsonObject(with: sent.body) as? [String: Any] else {
            throw CheckFailure(description: "Expected a captured production request")
        }
        try check(sent.id == "saved-job-plan", "Durable operation ID reaches transport")
        try check(sent.request.url?.path == "/v1/responses", "Uses Responses endpoint")
        try check(sent.request.httpMethod == "POST", "Uses POST")
        try check(payload["model"] as? String == "gpt-6.1-sol", "Text model remains unchanged")
        try check(StoryAI.imageModel == "gpt-image-2.5-flare", "Image model remains unchanged")
        try check((payload["reasoning"] as? [String: String])?["effort"] == "low", "Initial plan uses supported low reasoning")
        try check(payload["max_output_tokens"] as? Int == 6500, "Structured output budget is not cut")
        try check(payload["store"] as? Bool == true, "Response remains retrievable across long application suspension")
        let currentInput = try JSONSerialization.jsonObject(with: Data(inputText(payload).utf8)) as? [String: Any]
        try check(currentInput?["currentFamilyRequest"] as? String == idea, "Whole family idea has its own data boundary")
        let format = (payload["text"] as? [String: Any])?["format"] as? [String: Any]
        try check(format?["strict"] as? Bool == true, "Plan continues using a strict JSON schema")
        let schema = format?["schema"] as? [String: Any]
        let properties = schema?["properties"] as? [String: Any]
        try check((schema?["required"] as? [String])?.contains("castRoster") == true, "New plans require the typed cast roster")
        try check(properties?["visualCharacter"] == nil, "New plan schema has no parallel legacy cast description")
        try check(result.castRoster?.count == 3, "Typed cast decodes with the plan")
        return result
    }

    private static func checkEnvelopes(_ story: StorySession) async throws {
        let transport = StoryBackgroundTransport.shared
        let cases: [([String: Any], String)] = [
            (["status": "incomplete", "incomplete_details": ["reason": "max_output_tokens"], "output": [["type": "message", "content": [text("{\"title\":\"Не закончено")]]]], "outputLimit"),
            (["status": "incomplete", "incomplete_details": ["reason": "content_filter"], "output": []], "refused"),
            (["status": "incomplete", "incomplete_details": ["reason": "other"], "output": []], "incompleteResponse"),
            (["status": "incomplete"], "incompleteResponse"),
            (["status": "failed", "error": ["code": "server_error"]], "generationFailed"),
            (["status": "failed", "output": []], "generationFailed"),
            (["status": "completed", "error": ["code": "server_error"], "output": []], "generationFailed"),
            (["status": "completed", "output": [["type": "message", "content": [["type": "refusal", "refusal": "Cannot comply"]]]]], "refused"),
            (["status": "completed", "output": [["type": "message", "content": [text("Начало"), ["type": "refusal"]]]]], "refused"),
            (["status": "queued", "output": []], "invalidResponse"),
            (["status": "in_progress", "output": []], "invalidResponse"),
            (["status": "cancelled", "output": []], "generationFailed"),
            (["status": "completed", "output": []], "invalidResponse"),
            (["status": "completed", "output": [["type": "message", "content": [text(" \n ")]]]], "invalidResponse"),
            (["status": "completed", "output": [["type": "message", "content": [text("Есть начало"), ["type": "output_text"]]]]], "invalidResponse")
        ]
        for (index, entry) in cases.enumerated() {
            transport.mode = .response(try json(entry.0), 200)
            try await expectError(entry.1, "Envelope case \(index)") { _ = try await StoryAI.middle(for: story) }
        }
        transport.mode = .response(Data("malformed".utf8), 200)
        try await expectError("invalidResponse", "Malformed HTTP body") { _ = try await create() }
        // Text can span multiple message items as well as multiple content items.
        transport.mode = .response(try json(["status": "completed", "output": [
            ["type": "message", "content": [text("  Первая "), text("строка.\n\n")]],
            ["type": "message", "content": [text("Вторая строка!  ")]]
        ]]), 200)
        let combined = try await StoryAI.middle(for: story)
        try check(combined == "Первая строка.\n\nВторая строка!", "Every text chunk stays in order with internal whitespace intact")
    }

    private static func checkContinuationPayload(_ story: StorySession) async throws {
        let beat: [String: Any] = ["foundNarration": "Нашли след.", "buildNarration": "Встретили стража.", "buildTask": "Придумайте пароль.", "constructionPurpose": "Открыть ворота.", "foundScene": "Tracks in the snow.", "buildScene": "The guard at the gate.", "userFacts": [idea]]
        StoryBackgroundTransport.shared.mode = .response(try envelope([String(decoding: try json(beat), as: UTF8.self)]), 200)
        _ = try await StoryAI.afterDiscovery(for: story)
        let body = StoryBackgroundTransport.shared.sent.last!.body
        let payload = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        try check((payload["reasoning"] as? [String: String])?["effort"] == "medium", "Continuation reasoning remains unchanged")
        try check(payload["max_output_tokens"] as? Int == 4300, "Continuation output budget remains unchanged")
    }

    private static func checkCastValidation(photo: Data) async throws {
        let transport = StoryBackgroundTransport.shared
        var cases: [(String, [[String: Any]], Bool)] = []
        func add(_ label: String, hasPhoto: Bool = true, change: (inout [[String: Any]]) -> Void) {
            var roster = familyRoster
            change(&roster)
            cases.append((label, roster, hasPhoto))
        }
        add("Duplicate normalized ID") { $0[1]["id"] = "  CHILD-1  " }
        add("Duplicate normalized name") { $0[1]["name"] = " аСя " }
        add("Alias collides with another canonical name") { $0[1]["aliases"] = ["Ася"] }
        add("Same alias belongs to two people") { $0[1]["aliases"] = [" ДОЧКА "] }
        add("Duplicate photo identity") { $0[1]["photoIndex"] = 1 }
        add("Zero photo identity") { $0[1]["photoIndex"] = 0 }
        add("Negative photo identity") { $0[1]["photoIndex"] = -1 }
        add("Fictional hero cannot take a photo participant index") { $0[3]["photoIndex"] = 4 }
        add("Fictional hero cannot take a photo participant reference") { $0[3]["photoRef"] = "fourth face" }
        add("Unknown member kind") { $0[1]["kind"] = "unknown" }
        add("Empty member identity") { $0[1]["id"] = " \n " }
        add("Empty canonical name") { $0[1]["name"] = " " }
        add("Empty appearance") { $0[1]["visualDescription"] = " " }
        add("Empty alias") { $0[1]["aliases"] = [" "] }
        add("Empty photo reference") { $0[1]["photoRef"] = " " }
        add("Photo references require an actual photo", hasPhoto: false) { _ in }
        for (description, roster, hasPhoto) in cases {
            var invalid = familyPlan
            invalid["castRoster"] = roster
            transport.mode = .response(try envelope([String(decoding: try json(invalid), as: UTF8.self)]), 200)
            let count = transport.sent.count
            try await expectError("invalidResponse", description) {
                _ = try await StoryAI.createPlan(previousStories: [], idea: familyIdea, mascotStory: false, castPhotoData: hasPhoto ? photo : nil)
            }
            try check(transport.sent.count == count + 1, "\(description): invalid cast does not trigger another paid request")
        }
        for roster: [[String: Any]]? in [nil, []] {
            var invalid = familyPlan
            invalid["castRoster"] = roster
            transport.mode = .response(try envelope([String(decoding: try json(invalid), as: UTF8.self)]), 200)
            try await expectError("invalidResponse", "New plan requires a nonempty roster") {
                _ = try await StoryAI.createPlan(previousStories: [], idea: familyIdea, mascotStory: false, castPhotoData: photo)
            }
        }
        var selfAlias = familyPlan
        var roster = familyRoster
        roster[0]["aliases"] = ["Ася", "Асю", "дочка", " ДОЧКА "]
        selfAlias["castRoster"] = roster
        transport.mode = .response(try envelope([String(decoding: try json(selfAlias), as: UTF8.self)]), 200)
        let accepted = try await StoryAI.createPlan(previousStories: [], idea: familyIdea, mascotStory: false, castPhotoData: photo)
        try check(accepted.castRoster?.count == 4, "Own name and repeated own aliases do not invent additional members")
    }

    private static func checkCanonicalContinuation(_ plan: StoryPlan) async throws {
        let transport = StoryBackgroundTransport.shared
        let story = StorySession(plan: plan, mascotStory: false, initialIdea: familyIdea)
        let discovery: [String: Any] = ["foundNarration": "Нашли след.", "buildNarration": "Страж ждёт сигнала.", "buildTask": "Придумайте сигнал.", "constructionPurpose": "Ответить стражу.", "foundScene": "A path.", "buildScene": "A gate.", "userFacts": [familyIdea]]
        let build: [String: Any] = ["middleNarration": "Страж услышал сигнал.", "playNarration": "Впереди мост.", "playTask": "Выберите путь.", "middleScene": "A guard.", "playScene": "A bridge.", "choiceA": "Позвать", "choiceB": "Подойти", "userFacts": [familyIdea]]
        let ending: [String: Any] = ["narration": "Колокол нашёлся.", "finalScene": "The team rings a bell.", "userFacts": [familyIdea]]
        let calls: [(String, [String: Any], () async throws -> Void)] = [
            ("discovery", discovery, { _ = try await StoryAI.afterDiscovery(for: story) }),
            ("build", build, { _ = try await StoryAI.afterBuilding(for: story) }),
            ("ending", ending, { _ = try await StoryAI.endingBeat(for: story) })
        ]
        for (name, response, call) in calls {
            transport.mode = .response(try envelope([String(decoding: try json(response), as: UTF8.self)]), 200)
            try await call()
            let payload = try JSONSerialization.jsonObject(with: transport.sent.last!.body) as! [String: Any]
            try checkCanonicalCast(in: inputText(payload), roster: familyRoster, label: name)
        }
        transport.mode = .response(try envelope(["Продолжение."]), 200)
        _ = try await StoryAI.middle(for: story)
        let payload = try JSONSerialization.jsonObject(with: transport.sent.last!.body) as! [String: Any]
        try checkCanonicalCast(in: inputText(payload), roster: familyRoster, label: "legacy middle continuation")
    }

    private static func checkPreviousStoryBoundary(photo: Data) async throws {
        var previous: [StorySession] = []
        for index in 0..<5 {
            var old = plan
            old["title"] = "OLD_TITLE_\(index)"
            old["introduction"] = "OLD_INTRODUCTION_\(index)"
            old["buildTask"] = "OLD_TASK_\(index)"
            old["userFacts"] = ["OLD_USER_FACT_\(index)"]
            old["storyGoal"] = "OLD_GOAL_\(index)"
            old["gentleObstacle"] = "OLD_OBSTACLE_\(index)"
            let decoded = try JSONDecoder().decode(StoryPlan.self, from: json(old))
            previous.append(StorySession(plan: decoded, mascotStory: false, initialIdea: "OLD_CAST_\(index)"))
        }
        let transport = StoryBackgroundTransport.shared
        transport.mode = .response(try envelope([String(decoding: try json(familyPlan), as: UTF8.self)]), 200)
        for suppliedPhoto: Data? in [nil, photo] {
            // A no-photo response uses a photo-free roster so it remains valid.
            let responsePlan = suppliedPhoto == nil ? plan : familyPlan
            transport.mode = .response(try envelope([String(decoding: try json(responsePlan), as: UTF8.self)]), 200)
            _ = try await StoryAI.createPlan(previousStories: previous, idea: familyIdea, mascotStory: false, castPhotoData: suppliedPhoto)
            let payload = try JSONSerialization.jsonObject(with: transport.sent.last!.body) as! [String: Any]
            let input = try inputText(payload)
            let object = try JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
            try check(object["currentFamilyRequest"] as? String == familyIdea, "Current family speech remains exact and separate from history")
            let variety = object["varietyContext"] as? [[String: Any]] ?? []
            try check(variety.count == 3, "Only three previous goals and obstacles are used for variety")
            for (index, item) in variety.enumerated() {
                try check(Set(item.keys) == Set(["goal", "obstacle"]), "Previous context contains only goal and obstacle")
                try check(item["goal"] as? String == "OLD_GOAL_\(index)" && item["obstacle"] as? String == "OLD_OBSTACLE_\(index)", "Previous goals stay in their own context")
            }
            for forbidden in ["OLD_TITLE_", "OLD_INTRODUCTION_", "OLD_TASK_", "OLD_USER_FACT_", "OLD_CAST_"] {
                try check(!input.contains(forbidden), "Old identity/narration material is not copied into current family data: \(forbidden)")
            }
        }
    }

    private static func checkTransport() async throws {
        let transport = StoryBackgroundTransport.shared
        for error: Error in [StoryTransportError.timedOut, StoryTransportError.interrupted, CancellationError()] {
            transport.mode = .failure(error)
            try await expectError(label(error), "Preserve typed transport error") { _ = try await create() }
        }
        transport.mode = .failure(NSError(domain: "OfflineTransport", code: 1))
        try await expectError("network", "Unknown transport error") { _ = try await create() }
        for (status, expected) in [(401, "unauthorized"), (403, "forbidden"), (429, "limited"), (503, "server(503)")] {
            transport.mode = .response(Data("{}".utf8), status)
            try await expectError(expected, "HTTP \(status)") { _ = try await create() }
        }
        transport.mode = .response(try json(["error": ["code": "unsupported_country_region_territory"]]), 403)
        try await expectError("unsupportedRegion", "Region restriction") { _ = try await create() }
        let oldCount = transport.sent.count
        PersonalKeyStore.key = nil
        try await expectError("missingKey", "No credential") { _ = try await create() }
        try check(transport.sent.count == oldCount, "Missing key never dispatches a request")
        PersonalKeyStore.key = "offline-placeholder-not-a-credential"

        transport.mode = .responseAfterCancellation(try envelope([String(decoding: try json(plan), as: UTF8.self)]))
        let cancelledResponse = await Task { () -> String in
            do { _ = try await create(); return "accepted" } catch { return label(error) }
        }.value
        try check(cancelledResponse == "cancelled", "Cancellation just before HTTP success is not accepted as a new story")

        let beforeCancelledTask = transport.sent.count
        let cancelledBeforeSend = await Task { () -> String in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await create(); return "accepted" } catch { return label(error) }
        }.value
        try check(cancelledBeforeSend == "cancelled", "Already-cancelled task exits")
        try check(transport.sent.count == beforeCancelledTask, "Already-cancelled task sends nothing")
    }

    private static func checkFamilyPlan(photo: Data) async throws -> StoryPlan {
        let transport = StoryBackgroundTransport.shared
        let photoPlan = familyPlan
        transport.mode = .response(try envelope([String(decoding: try json(photoPlan), as: UTF8.self)]), 200)
        let requestsBefore = transport.sent.count
        let result = try await StoryAI.createPlan(previousStories: [], idea: familyIdea, mascotStory: false, castPhotoData: photo)
        try check(transport.sent.count == requestsBefore + 1, "Photo analysis and story planning use a single API call")
        let sent = transport.sent.last!
        let payload = try JSONSerialization.jsonObject(with: sent.body) as! [String: Any]
        let messages = payload["input"] as? [[String: Any]]
        let content = messages?.first?["content"] as? [[String: Any]] ?? []
        try check(content.count == 2, "Initial story request includes text and one photo")
        let textPart = content.first { $0["type"] as? String == "input_text" }
        let imagePart = content.first { $0["type"] as? String == "input_image" }
        let currentInput = try JSONSerialization.jsonObject(with: Data((textPart?["text"] as? String ?? "").utf8)) as? [String: Any]
        try check(currentInput?["currentFamilyRequest"] as? String == familyIdea, "Photo does not replace or truncate complete family speech")
        try check(imagePart?["image_url"] as? String == "data:image/jpeg;base64," + photo.base64EncodedString(), "Initial request includes every original JPEG byte")
        try check(imagePart?["detail"] as? String == "high", "Visible cast receives detailed image input")
        try check(payload["model"] as? String == "gpt-6.1-sol", "Photo story uses the existing text model")
        try check((payload["reasoning"] as? [String: String])?["effort"] == "low", "Photo does not add a slower reasoning configuration")
        try check(payload["max_output_tokens"] as? Int == 6500, "Rich photo story retains full output budget")
        try check(result.userFacts == [familyIdea], "Family voice facts remain intact with a photo")
        try check(result.castRoster?.count == 4, "Three photo participants and one fictional hero stay exactly four members")
        try check(result.castRoster?.filter { $0.kind == "participant" }.count == 3, "Photo participants are distinct from fictional cast")
        try check(result.castRoster?.compactMap(\.photoIndex) == [1, 2, 3], "Each photo participant retains one unique photo identity")
        try check(result.castRoster?.first?.aliases == ["Асю", "дочка"], "Name forms and relationship aliases belong to the same child")
        try check(result.visualCharacter == nil, "New plan has no second free-text cast list")

        _ = try await StoryAI.createPlan(previousStories: [], idea: "", mascotStory: false, castPhotoData: photo)
        try check(transport.sent.count == requestsBefore + 2, "Photo-only wish still creates exactly one planning request")
        let beforeEmptyPhoto = transport.sent.count
        try await expectError("missingCastPhoto", "Empty initial photo is not silently dropped") {
            _ = try await StoryAI.createPlan(previousStories: [], idea: idea, mascotStory: false, castPhotoData: Data())
        }
        try check(transport.sent.count == beforeEmptyPhoto, "Empty initial photo fails before a paid request")
        return result
    }

    private static func multipartFile(_ filename: String, in sent: StoryBackgroundTransport.Sent) throws -> Data {
        let header = Data("Content-Disposition: form-data; name=\"image[]\"; filename=\"\(filename)\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        guard let contentType = sent.request.value(forHTTPHeaderField: "Content-Type"),
              contentType.hasPrefix("multipart/form-data; boundary="),
              let start = sent.body.range(of: header) else {
            throw CheckFailure(description: "Missing \(filename) JPEG image[] part")
        }
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        guard let end = sent.body.range(of: Data("\r\n--\(boundary)".utf8), in: start.upperBound..<sent.body.endIndex) else {
            throw CheckFailure(description: "Missing boundary after \(filename)")
        }
        return sent.body.subdata(in: start.upperBound..<end.lowerBound)
    }

    private static func checkFamilyImages(plan: StoryPlan, photo: Data) async throws {
        let transport = StoryBackgroundTransport.shared
        let returnedImage = Data("offline-generated-image".utf8)
        UIImage.decodedSizes[returnedImage] = CGSize(width: 1024, height: 1536)
        transport.mode = .response(try json(["data": [["b64_json": returnedImage.base64EncodedString()]]]), 200)
        let filename = "family-reference.jpg"
        StoryPhotoStorage.files = [filename: photo]
        StoryPhotoStorage.reads = []
        UIImage.loadedNames = []
        var story = StorySession(plan: plan, mascotStory: false, initialIdea: familyIdea)
        story.castPhotoFilename = filename
        let stages: [ImageStage] = [.opening, .search, .found, .build, .middle, .play, .ending]
        for stage in stages {
            let count = transport.sent.count
            let generated = try await StoryAI.image(for: story, stage: stage)
            try check(generated == returnedImage, "\(stage): generated image decodes")
            try check(transport.sent.count == count + 1, "\(stage): exactly one image request, no character sheet")
            let sent = transport.sent.last!
            try check(sent.request.url?.path == "/v1/images/edits", "\(stage): family reference uses image edits")
            let submitted = try multipartFile("family.jpg", in: sent)
            try check(submitted == photo, "\(stage): exact original family photo sent, including binary tail")
            let bodyText = String(decoding: sent.body, as: UTF8.self)
            try check(!bodyText.contains("filename=\"fox.jpg\""), "\(stage): family is not replaced or joined by an unselected mascot")
            try check(bodyText.contains("name=\"model\"\r\n\r\ngpt-image-2.5-flare\r\n"), "\(stage): image model unchanged")
            try check(bodyText.contains("name=\"quality\"\r\n\r\nmedium\r\n"), "\(stage): image quality unchanged")
            try check(bodyText.contains("name=\"size\"\r\n\r\n1024x1536\r\n"), "\(stage): portrait size unchanged")
            try check(!bodyText.contains("name=\"input_fidelity\""), "\(stage): no unverified input_fidelity field")
            try checkCanonicalCast(in: bodyText, roster: familyRoster, label: "image \(stage)")
            try check(bodyText.contains(familyIdea), "\(stage): family-provided names and casting wishes accompany photo")
        }
        try check(StoryPhotoStorage.reads == Array(repeating: filename, count: stages.count), "Every stage reloads the original saved photo")
        try check(UIImage.loadedNames.isEmpty, "No mascot asset is loaded for a family-only reference")

        // An explicitly selected fox can accompany the family using two distinct references.
        story.mascotStory = true
        _ = try await StoryAI.image(for: story, stage: .opening)
        let combined = transport.sent.last!
        try check(tryMultipartFile("family.jpg", in: combined) == photo, "Family stays the first reference when the fox participates")
        try check(tryMultipartFile("fox.jpg", in: combined) == UIImage.mascotData, "Explicit mascot has a separate reference")
        let combinedText = String(decoding: combined.body, as: UTF8.self)
        try check(combinedText.range(of: "filename=\"family.jpg\"")!.lowerBound < combinedText.range(of: "filename=\"fox.jpg\"")!.lowerBound, "Family reference precedes mascot reference")

        // Old persisted stories have no typed roster and retain their old appearance fallback.
        var oldPlan = self.plan
        oldPlan.removeValue(forKey: "castRoster")
        oldPlan["visualCharacter"] = "LEGACY_CAST_APPEARANCE_FALLBACK"
        let legacyPlan = try JSONDecoder().decode(StoryPlan.self, from: json(oldPlan))
        try check(legacyPlan.castRoster == nil, "Old stored plans decode without a roster")
        story = StorySession(plan: legacyPlan, mascotStory: false, initialIdea: idea)
        _ = try await StoryAI.image(for: story, stage: .opening)
        let noPhoto = transport.sent.last!
        try check(noPhoto.request.url?.path == "/v1/images/generations", "No photo and no mascot still use image generations")
        let payload = try JSONSerialization.jsonObject(with: noPhoto.body) as! [String: Any]
        try check(payload["model"] as? String == "gpt-image-2.5-flare" && payload["quality"] as? String == "medium", "No-photo model and quality preserved")
        try check((payload["prompt"] as? String)?.contains("LEGACY_CAST_APPEARANCE_FALLBACK") == true, "Old stored plans retain their appearance fallback")
        story.mascotStory = nil
        _ = try await StoryAI.image(for: story, stage: .opening)
        let legacyMascot = transport.sent.last!
        try check(legacyMascot.request.url?.path == "/v1/images/edits", "Legacy mascot story still uses image edits")
        try check(tryMultipartFile("fox.jpg", in: legacyMascot) == UIImage.mascotData, "Legacy mascot reference preserved")
        try check(!String(decoding: legacyMascot.body, as: UTF8.self).contains("filename=\"family.jpg\""), "Legacy story never gains an unrelated family photo")

        story.castPhotoFilename = filename
        story.mascotStory = nil
        _ = try await StoryAI.image(for: story, stage: .opening)
        try check(!String(decoding: transport.sent.last!.body, as: UTF8.self).contains("filename=\"fox.jpg\""), "Photo story without mascot selection never gains a fox by legacy fallback")
        for missingData in [Data?.none, Data?.some(Data())] {
            StoryPhotoStorage.files[filename] = missingData
            let beforeMissing = transport.sent.count
            try await expectError("missingCastPhoto", "Missing or empty family photo fails explicitly") {
                _ = try await StoryAI.image(for: story, stage: .ending)
            }
            try check(transport.sent.count == beforeMissing, "Missing family photo fails before any request or mascot substitution")
        }
    }

    private static func tryMultipartFile(_ filename: String, in sent: StoryBackgroundTransport.Sent) -> Data? {
        try? multipartFile(filename, in: sent)
    }

    private static func checkImageDecode(_ story: StorySession) async throws {
        let transport = StoryBackgroundTransport.shared
        let oldImage = Data("previous-good-cached-image".utf8)
        let invalidImage = Data("HTTP 200, but this base64 payload is not an image".utf8)
        let zeroWidth = Data("decoded-image-with-zero-width".utf8)
        let zeroHeight = Data("decoded-image-with-zero-height".utf8)
        UIImage.decodedSizes[zeroWidth] = CGSize(width: 0, height: 1536)
        UIImage.decodedSizes[zeroHeight] = CGSize(width: 1024, height: 0)
        for (description, bytes) in [("Non-image base64", invalidImage), ("Zero decoded width", zeroWidth), ("Zero decoded height", zeroHeight), ("Empty image bytes", Data())] {
            transport.mode = .response(try json(["data": [["b64_json": bytes.base64EncodedString()]]]), 200)
            var nextImage = oldImage
            try await expectError("invalidResponse", description) {
                nextImage = try await StoryAI.image(for: story, stage: .opening)
            }
            try check(nextImage == oldImage, "\(description) cannot replace a previously accepted image")
        }
        try check(UIImage.decodedInputs.contains(invalidImage), "Base64 non-image bytes are checked by the UIKit decoder boundary")

        let validBinary = Data([0xff, 0xd8, 0, 0x81, 0xfe, 0x0d, 0x0a, 0xff, 0xd9])
        UIImage.decodedSizes[validBinary] = CGSize(width: 1024, height: 1536)
        transport.mode = .response(try json(["data": [["b64_json": validBinary.base64EncodedString()]]]), 200)
        let accepted = try await StoryAI.image(for: story, stage: .opening)
        try check(accepted == validBinary, "Validated generated image retains every original binary byte")
        try check(UIImage.decodedInputs.last == validBinary, "Successful image is decoded before its bytes are accepted")
    }

    private static func checkRemotePolling() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lis-remote-checks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let responseID = "resp_offline_background"
        let queued = try json(["id": responseID, "status": "queued"])
        let writing = try json(["id": responseID, "status": "in_progress"])
        let complete = try json(["id": responseID, "status": "completed", "output": [["type": "message", "content": [text("Закончен весь рассказ.")]]]])
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer offline-value-not-a-key", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let steps = PollReplies([.result(queued, 200), .result(writing, 200), .result(complete, 200)])
        let poller = StoryResponsePolling(rootURL: root, fetch: { try await steps.fetch($0) }, pause: {})
        let data = try await poller.resolve(initial: queued, id: "steps", request: request)
        try check(data == complete, "Queued and writing responses resolve only to terminal output")
        let calls = await steps.history()
        try check(calls.count == 3 && calls.allSatisfy { $0.httpMethod == "GET" }, "Repeated checks are GETs; generation POST is never repeated")
        try check(calls.allSatisfy { $0.url?.path == "/v1/responses/\(responseID)" && $0.httpBody == nil }, "Poll URL uses only the saved response ID, with no story/photo body")
        try check(calls.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == request.value(forHTTPHeaderField: "Authorization") }, "GET authenticates with the request key held only in memory")
        let saved = try String(contentsOf: root.appendingPathComponent("steps.json"), encoding: .utf8)
        try check(!saved.contains("Bearer") && !saved.contains("offline-value"), "Durable server receipt contains no credential")
        try check(!StoryResponsePolling.canResume("steps", rootURL: root), "Completed invalid model output will not be repeatedly treated as pending")
        try check(StoryResponsePolling.canResume("steps", rootURL: root, includeCompleted: true), "Completed output remains recoverable when the local commit failed")

        let unused = PollReplies([])
        let restoredComplete = StoryResponsePolling(rootURL: root, fetch: { try await unused.fetch($0) }, pause: {})
        let cached = try await restoredComplete.resolve(initial: queued, id: "steps", request: request)
        try check(cached == complete, "Terminal output survives reconstruction without a server request")
        let unusedCalls = await unused.history()
        try check(unusedCalls.isEmpty, "Cached terminal response never contacts the server again")

        let disconnected = PollReplies([.failure(URLError(.notConnectedToInternet))])
        let first = StoryResponsePolling(rootURL: root, fetch: { try await disconnected.fetch($0) }, pause: {})
        try await expectError("responseRetrieval", "A failed GET preserves the server job") {
            _ = try await first.resolve(initial: queued, id: "restart", request: request)
        }
        try check(StoryResponsePolling.canResume("restart", rootURL: root), "A server ID is durable before the first GET")
        let afterRestart = PollReplies([.result(complete, 200)])
        let restored = StoryResponsePolling(rootURL: root, fetch: { try await afterRestart.fetch($0) }, pause: {})
        let resumed = try await restored.resolve(initial: queued, id: "restart", request: request)
        let resumedCalls = await afterRestart.history()
        try check(resumed == complete && resumedCalls.count == 1 && resumedCalls[0].httpMethod == "GET", "After relaunch, the same server result is retrieved without a new creation")

        let expired = PollReplies([.result(Data(), 404)])
        let expiredPoller = StoryResponsePolling(rootURL: root, fetch: { try await expired.fetch($0) }, pause: {})
        try await expectError("responseExpired", "Expired temporary responses have a specific error") {
            _ = try await expiredPoller.resolve(initial: queued, id: "expired", request: request)
        }
        try check(!StoryResponsePolling.canResume("expired", rootURL: root), "Expired ID cannot enter a permanent retry loop")

        let mismatch = PollReplies([.result(try json(["id": "resp_other", "status": "completed"]), 200)])
        let mismatchedPoller = StoryResponsePolling(rootURL: root, fetch: { try await mismatch.fetch($0) }, pause: {})
        try await expectError("responseRetrieval", "A result from another server ID is rejected") {
            _ = try await mismatchedPoller.resolve(initial: queued, id: "mismatch", request: request)
        }
        try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("mismatch.result").path), "Unrelated response cannot become a cached story")

        let held = HeldPoll()
        let cancellable = StoryResponsePolling(rootURL: root, fetch: { try await held.fetch($0) }, pause: {})
        let pending = Task { try await cancellable.resolve(initial: queued, id: "cancelled", request: request) }
        for _ in 0..<2000 {
            if await held.isWaiting() { break }
            await Task.yield()
        }
        let waiting = await held.isWaiting()
        try check(waiting, "Cancellation scenario reaches the in-flight GET")
        await cancellable.cancel(id: "cancelled", request: nil)
        await held.complete(complete)
        try await expectError("cancelled", "A late successful GET after user cancellation is ignored") { _ = try await pending.value }
        try check(!StoryResponsePolling.canResume("cancelled", rootURL: root), "Cancellation remains durable across reconstruction")
        try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("cancelled.result").path), "Late canceled output is not cached")

        let cancellation = PollReplies([.failure(URLError(.networkConnectionLost)), .result(try json(["id": responseID, "status": "cancelled"]), 200)])
        let cancelServer = StoryResponsePolling(rootURL: root, fetch: { try await cancellation.fetch($0) }, pause: {})
        try await expectError("responseRetrieval", "Prepare a known active server ID") { _ = try await cancelServer.resolve(initial: writing, id: "cancel-server", request: request) }
        await cancelServer.cancel(id: "cancel-server", request: request)
        let cancelCalls = await cancellation.history()
        try check(cancelCalls.count == 2 && cancelCalls[1].httpMethod == "POST" && cancelCalls[1].url?.path == "/v1/responses/\(responseID)/cancel", "Explicit cancellation targets the known background response")
        await poller.finish(id: "steps")
        try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("steps.result").path), "Committed output can be removed from the temporary journal")
    }

    private static func checkHardWaitDeadlines() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lis-hard-wait-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let responseID = "resp_hard_deadline"
        let queued = try json(["id": responseID, "status": "in_progress"])
        let complete = try json(["id": responseID, "status": "completed", "output": [["type": "message", "content": [text("Готово")]]]])
        let request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)

        // This real URLSession request never receives headers or body. The hard
        // deadline must cancel its dataTask rather than relying on an idle timeout.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NeverAnswerProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let network = StoryResponsePolling(rootURL: root, fetch: { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as! HTTPURLResponse).statusCode)
        }, pause: {}, maximumWait: 1, requestLimit: 0.1)
        let began = Date()
        try await expectError("responseRetrieval", "A real URLSession that never responds has a hard deadline") {
            _ = try await network.resolve(initial: queued, id: "no-http-answer", request: request)
        }
        try check(Date().timeIntervalSince(began) < 2, "A blocked network read cannot keep the poller awaiting forever")
        for _ in 0..<100 {
            if NeverAnswerProtocol.counts().1 > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let counts = NeverAnswerProtocol.counts()
        try check(counts.0 == 1 && counts.1 == 1, "Timeout actually cancels the underlying URLSession request")
        try check(StoryResponsePolling.canResume("no-http-answer", rootURL: root), "A timed-out GET keeps the known server ID")

        // A custom dependency may ignore Task.cancel entirely. Structured task
        // groups would hang waiting for it; the deadline race must still return.
        let held = HeldPoll()
        let ignoresCancellation = StoryResponsePolling(rootURL: root, fetch: { try await held.fetch($0) }, pause: {}, maximumWait: 1, requestLimit: 0.05)
        let startHeld = Date()
        try await expectError("responseRetrieval", "A dependency ignoring cancellation cannot block the deadline") {
            _ = try await ignoresCancellation.resolve(initial: queued, id: "ignores-cancel", request: request)
        }
        try check(Date().timeIntervalSince(startHeld) < 1, "Deadline returns without waiting for a noncooperative child")
        await held.complete(complete)
        for _ in 0..<10 { await Task.yield() }
        try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("ignores-cancel.result").path), "A late timed-out dependency cannot cache a result")

        // Elapsed wall time, rather than the number of polls, bounds an attempt.
        let clock = TestWallClock()
        let steps = PollReplies(Array(repeating: .result(queued, 200), count: 5))
        let timed = StoryResponsePolling(rootURL: root, fetch: { request in
            let answer = try await steps.fetch(request)
            clock.advance(25)
            return answer
        }, pause: {}, now: { clock.read() }, maximumWait: 60)
        try await expectError("responseStillRunning", "Slow successful GETs share one overall time budget") {
            _ = try await timed.resolve(initial: queued, id: "overall-time", request: request)
        }
        let pollCalls = await steps.history()
        try check(pollCalls.count <= 3, "The overall deadline ends polling long before 200 slow requests")

        // Reproduce an 88-minute-old receipt from the prior app format. Relaunch
        // cannot give it a fresh five-minute budget without an explicit user retry.
        let old = Date().addingTimeInterval(-88 * 60)
        let legacyReceipt: [String: Any] = ["responseID": responseID, "startedAt": old.timeIntervalSinceReferenceDate, "phase": "in_progress"]
        try json(legacyReceipt).write(to: root.appendingPathComponent("old-88-minutes.json"))
        let pending = PollReplies([.result(complete, 200)])
        let restored = StoryResponsePolling(rootURL: root, fetch: { try await pending.fetch($0) }, pause: {})
        try await expectError("responseStillRunning", "An 88-minute-old attempt stops before any new GET") {
            _ = try await restored.resolve(initial: queued, id: "old-88-minutes", request: request)
        }
        let noCalls = await pending.history()
        try check(noCalls.isEmpty, "Reopening an expired attempt neither polls nor creates another response")
        let resumed = try await restored.resolve(initial: queued, id: "old-88-minutes", request: request, attemptStartedAt: Date())
        let resumedCalls = await pending.history()
        try check(resumed == complete && resumedCalls.count == 1, "An explicit retry retrieves the same server response under a new wait budget")

        let receiptData = try Data(contentsOf: root.appendingPathComponent("old-88-minutes.json"))
        let metadata = try JSONSerialization.jsonObject(with: receiptData) as! [String: Any]
        try check(metadata["pollCount"] as? Int == 1 && metadata["lastHTTPStatus"] as? Int == 200, "Non-content diagnostics record the last real poll")
        await restored.cancel(id: "old-88-minutes", request: nil)
        let cancelledData = try Data(contentsOf: root.appendingPathComponent("old-88-minutes.json"))
        let cancelled = try JSONSerialization.jsonObject(with: cancelledData) as! [String: Any]
        try check(cancelled["phase"] as? String == "cancelled", "Cancellation preserves safe diagnostics instead of destroying the evidence")
    }

    private static func checkSuspendedRecoveryAndCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lis-background-recovery-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let responseID = "resp_retained_after_background"
        let queued = try json(["id": responseID, "status": "in_progress", "store": true])
        let complete = try json(["id": responseID, "status": "completed", "store": true, "output": [["type": "message", "content": [text("Та же самая сказка.")]]]])
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer offline-value-not-a-key", forHTTPHeaderField: "Authorization")

        let held = HeldPoll()
        let original = StoryResponsePolling(rootURL: root, fetch: { try await held.fetch($0) }, pause: {})
        let oldWaiter = Task { try await original.resolve(initial: queued, id: "same-job", request: request, retainResponse: true) }
        for _ in 0..<2000 {
            if await held.isWaiting() { break }
            await Task.yield()
        }
        let wasWaiting = await held.isWaiting()
        try check(wasWaiting, "Suspend while the foreground GET is waiting")
        oldWaiter.cancel()
        try await expectError("cancelled", "Backgrounding cancels only the local GET waiter promptly") { _ = try await oldWaiter.value }
        try check(StoryResponsePolling.canResume("same-job", rootURL: root), "The saved server ID survives local cancellation without a discarded marker")

        let replies = PollReplies([.result(complete, 200), .result(Data(), 503), .result(Data(), 204)])
        let restored = StoryResponsePolling(rootURL: root, fetch: { try await replies.fetch($0) }, pause: {})
        let recovered = try await restored.recoveryResponse(id: "same-job")
        try check(recovered != nil, "A new process recovers from the remote receipt without the original POST ACK")
        let recoveredObject = try JSONSerialization.jsonObject(with: recovered!) as! [String: Any]
        try check(recoveredObject["id"] as? String == responseID, "Recovery uses the original server response ID")
        let result = try await restored.resolve(initial: recovered!, id: "same-job", request: request, attemptStartedAt: Date(), retainResponse: true)
        try check(result == complete, "Foreground retrieval receives the already generated response")
        await held.complete(try json(["id": responseID, "status": "failed"]))
        for _ in 0..<10 { await Task.yield() }
        let cached = try await restored.recoveryResponse(id: "same-job")
        try check(cached == complete, "A cancelled GET's late response cannot overwrite the recovered result")
        await restored.cleanup(request: request)
        let beforeCommit = await replies.history()
        try check(beforeCommit.count == 1 && beforeCommit.first?.httpMethod == "GET", "An uncommitted result stays recoverable and is never deleted")
        await restored.finish(id: "same-job", request: request)
        let failedDeletion = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("same-job.json"))) as! [String: Any]
        try check(failedDeletion["cleanupPending"] as? Bool == true, "A failed server deletion remains durably queued after local commit")
        await restored.cleanup(request: request)
        let calls = await replies.history()
        try check(calls.map(\.httpMethod) == ["GET", "DELETE", "DELETE"], "Recovery never repeats a creation POST; deletion retries are explicit DELETEs")
        try check(calls.allSatisfy { $0.url?.path == "/v1/responses/\(responseID)" }, "Recovery and cleanup target exactly the original response")
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("same-job.json"))) as! [String: Any]
        try check(saved["phase"] as? String == "saved" && saved["cleanupPending"] as? Bool == false, "Successful deletion completes cleanup without deleting the local story")
        try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("same-job.result").path), "The redundant response body is removed after commit")

        let fastReplies = PollReplies([.result(Data(), 204)])
        let fast = StoryResponsePolling(rootURL: root, fetch: { try await fastReplies.fetch($0) }, pause: {})
        let fastResult = try await fast.resolve(initial: complete, id: "completed-ack", request: request, retainResponse: true)
        try check(fastResult == complete, "A completed creation ACK keeps its original output")
        await fast.finish(id: "completed-ack", request: request)
        let fastCalls = await fastReplies.history()
        try check(fastCalls.count == 1 && fastCalls[0].httpMethod == "DELETE", "A completed ACK is also deleted after the local commit")

        let cancelReplies = PollReplies([.failure(URLError(.networkConnectionLost)), .result(Data(), 200), .result(Data(), 204)])
        let cancelled = StoryResponsePolling(rootURL: root, fetch: { try await cancelReplies.fetch($0) }, pause: {})
        try await expectError("responseRetrieval", "Prepare a retained pending response for explicit cancellation") {
            _ = try await cancelled.resolve(initial: queued, id: "cancel-retained", request: request, retainResponse: true)
        }
        await cancelled.cancel(id: "cancel-retained", request: request)
        let cancelledCalls = await cancelReplies.history()
        try check(cancelledCalls.map(\.httpMethod) == ["GET", "POST", "DELETE"], "Explicit cancellation stops the known generation and deletes the stored response")
        let cancelledMetadata = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("cancel-retained.json"))) as! [String: Any]
        try check(cancelledMetadata["phase"] as? String == "cancelled" && cancelledMetadata["cleanupPending"] as? Bool == false, "Cancelled retention cleanup is persisted")
    }

    private static func checkCharacterArtPipeline(_ original: StorySession) async throws {
        var story = original
        let party = (story.plan.castRoster ?? []).map {
            StoryCharacterPassport(id: $0.id, name: $0.name, aliases: $0.aliases, appearance: $0.visualDescription, clothing: "FIXED_OUTFIT_" + $0.id, distinctiveDetails: "Fixed scarf, no other accessories")
        }
        let dragon = StoryCharacterPassport(id: "dragon", name: "Дракончик", aliases: ["Тоша"], appearance: "Small green dragon, two horns and a cream belly", clothing: "One red scarf, no other clothes", distinctiveDetails: "Purple wings, three yellow tail spots")
        let direction = StoryArtDirection(newCharacters: party + [dragon], visibleCharacterIDs: [party[0].id, dragon.id], outfitChanges: [])
        let transport = StoryBackgroundTransport.shared
        GenerationRequestContext.operationID = "offline-art-phase"
        defer { GenerationRequestContext.operationID = nil }
        transport.mode = .response(try envelope([String(decoding: JSONEncoder().encode(direction), as: UTF8.self)]), 200)
        story.foundItems = "FUTURE_FOUND_FACT_MUST_NOT_REACH_OPENING"
        let prepared = try await StoryAI.prepareArtDirection(for: story, stage: .opening)
        try check(prepared == direction, "Art direction registers an encounter and original participants with fixed clothing")
        let artSent = transport.sent.last!
        let artPayload = try JSONSerialization.jsonObject(with: artSent.body) as! [String: Any]
        try check(artSent.id == "offline-art-phase" && artPayload["model"] as? String == "gpt-6.1-sol", "Art metadata uses a dedicated durable operation and the selected text model")
        try check(artPayload["background"] as? Bool == false && artPayload["store"] as? Bool == false, "Small art checks use durable HTTP without retaining another server story")
        let artInput = try inputText(artPayload)
        try check(!artInput.contains("FUTURE_FOUND_FACT"), "An earlier scene does not see later family answers")
        story.characterPassports = party + [dragon]
        let changed = StoryCharacterPassport(id: dragon.id, name: dragon.name, aliases: dragon.aliases, appearance: dragon.appearance, clothing: "A random new blue outfit", distinctiveDetails: dragon.distinctiveDetails)
        let overwritten = StoryArtDirection(newCharacters: [changed], visibleCharacterIDs: [dragon.id], outfitChanges: [])
        transport.mode = .response(try envelope([String(decoding: JSONEncoder().encode(overwritten), as: UTF8.self)]), 200)
        try await expectError("invalidResponse", "Art metadata cannot overwrite an existing dragon's clothes") { _ = try await StoryAI.prepareArtDirection(for: story, stage: .found) }
        let inventedOutfit = StoryArtDirection(newCharacters: [], visibleCharacterIDs: [dragon.id], outfitChanges: [.init(characterID: dragon.id, clothing: "A blue coat", storyReason: "AN_EVENT_THAT_NEVER_HAPPENED")])
        transport.mode = .response(try envelope([String(decoding: JSONEncoder().encode(inventedOutfit), as: UTF8.self)]), 200)
        try await expectError("invalidResponse", "A clothing change needs actual story evidence") { _ = try await StoryAI.prepareArtDirection(for: story, stage: .found) }

        let sample = Data("ORIGINAL_CHECKED_CHARACTER_SAMPLE".utf8)
        let candidate = Data("GENERATED_VALID_IMAGE_BYTES".utf8)
        UIImage.decodedSizes[candidate] = CGSize(width: 1024, height: 1536)
        let refs = [StoryImageReference(filename: "cast-reference-1.jpg", characterIDs: [dragon.id], bytes: sample)]
        transport.mode = .response(try json(["data": [["b64_json": candidate.base64EncodedString()]]]), 200)
        let drawn = try await StoryAI.image(for: story, stage: .found, direction: direction, references: refs)
        let drawing = transport.sent.last!
        let bodyText = String(decoding: drawing.body, as: UTF8.self)
        try check(drawn == candidate && drawing.request.url?.path == "/v1/images/edits", "Subsequent scenes use image edits with the original pinned sample")
        try check(drawing.body.range(of: sample) != nil && bodyText.contains("cast-reference-1.jpg"), "The exact original sample bytes reach the model")
        try check(bodyText.contains(dragon.clothing) && bodyText.contains(dragon.distinctiveDetails) && bodyText.contains("EXACTLY ONE"), "The prompt fixes encounter design, clothing and one figure per visible ID")
        try check(!bodyText.contains("where appropriate, fantasy costumes"), "Family rendering no longer invites random costume redesigns")
        _ = try await StoryAI.image(for: story, stage: .found, direction: direction, references: refs, correction: "Remove the duplicated dragon", rejectedImage: candidate)
        let correction = String(decoding: transport.sent.last!.body, as: UTF8.self)
        try check(correction.contains("rejected-candidate.jpg") && correction.contains("FAILED draft") && correction.contains("Remove the duplicated dragon"), "The correction gets the rejected draft in a distinct role, preserving the permanent sample")

        let inspection = StoryImageInspection(passed: true, characters: direction.visibleCharacterIDs.map { .init(id: $0, count: 1, matchesAppearance: true, matchesClothing: true) }, unexpectedCharacters: false, issues: [])
        transport.mode = .response(try envelope([String(decoding: JSONEncoder().encode(inspection), as: UTF8.self)]), 200)
        GenerationRequestContext.operationID = "offline-check-phase"
        let checked = try await StoryAI.inspectImage(candidate, story: story, direction: direction, references: refs)
        try check(checked.accepts(direction), "A complete inspection can accept the correct cast")
        let checkSent = transport.sent.last!
        let checkPayload = try JSONSerialization.jsonObject(with: checkSent.body) as! [String: Any]
        let messages = checkPayload["input"] as! [[String: Any]]
        let images = (messages[0]["content"] as! [[String: Any]]).filter { $0["type"] as? String == "input_image" }
        try check(images.count == 2, "Inspection receives both the candidate and the fixed sample")
        try check((images[0]["image_url"] as? String)?.hasSuffix(candidate.base64EncodedString()) == true && (images[1]["image_url"] as? String)?.hasSuffix(sample.base64EncodedString()) == true, "Candidate comes first, so reference figures are not counted as candidate duplicates")
        try check(checkSent.id == "offline-check-phase" && checkPayload["model"] as? String == "gpt-6.1-sol", "Inspection uses its own persistent identity and the existing vision-capable text model")
        transport.mode = .response(try envelope(["{}"]), 200)
        try await expectError("invalidResponse", "Malformed verification is never treated as success") { _ = try await StoryAI.inspectImage(candidate, story: story, direction: direction, references: refs) }
    }

    private static func checkLocalIllustrationRecovery() async throws {
        let transport = StoryBackgroundTransport.shared
        let before = transport.sent.count
        let bytes = Data([0x53, 0x19, 0x77])
        UIImage.decodedSizes[bytes] = CGSize(width: 1024, height: 1536)
        transport.cached["saved-draw"] = try json(["data": [["b64_json": bytes.base64EncodedString()]]])
        transport.cached["invalid-draw"] = try json(["data": [["b64_json": Data([0x00]).base64EncodedString()]]])
        let recovered = await StoryAI.cachedIllustration(operationID: "saved-draw")
        let invalid = await StoryAI.cachedIllustration(operationID: "invalid-draw")
        let missing = await StoryAI.cachedIllustration(operationID: "absent-draw")
        try check(recovered == bytes, "Local recovery decodes the exact existing image response")
        try check(invalid == nil && missing == nil, "Invalid or missing cached JPEGs are never displayed")
        try check(transport.sent.count == before, "Local illustration recovery makes no API requests")
    }

    static func main() async throws {
        let plan = try await checkPlanAndPayload()
        let firstPayload = try JSONSerialization.jsonObject(with: StoryBackgroundTransport.shared.sent.first!.body) as! [String: Any]
        try check(firstPayload["background"] as? Bool == true && firstPayload["store"] as? Bool == true, "Text creation retains its server result for recovery after long suspension")
        let story = StorySession(plan: plan, mascotStory: false, initialIdea: idea)
        try await checkEnvelopes(story)
        try await checkContinuationPayload(story)
        try await checkTransport()
        var photo = Data([0xff, 0xd8, 0, 0x81, 0xfe])
        photo.append(Data("\r\nORIGINAL_FAMILY_PHOTO_TAIL\r\n".utf8))
        photo.append(contentsOf: [0xff, 0xd9])
        let photoPlan = try await checkFamilyPlan(photo: photo)
        try await checkCastValidation(photo: photo)
        try await checkPreviousStoryBoundary(photo: photo)
        // A stored plan can carry both formats during migration; the typed
        // roster must take precedence rather than create a second cast.
        var savedPlan = try JSONSerialization.jsonObject(with: JSONEncoder().encode(photoPlan)) as! [String: Any]
        savedPlan["visualCharacter"] = legacyCastMarker
        let canonicalPlan = try JSONDecoder().decode(StoryPlan.self, from: json(savedPlan))
        try await checkCanonicalContinuation(canonicalPlan)
        try await checkFamilyImages(plan: canonicalPlan, photo: photo)
        try await checkImageDecode(story)
        try await checkRemotePolling()
        try await checkHardWaitDeadlines()
        try await checkSuspendedRecoveryAndCleanup()
        try await checkCharacterArtPipeline(story)
        try await checkLocalIllustrationRecovery()
        print("PASS: \(assertions) checks against production StoryAI request construction and Responses parsing. No network, real credentials or device access.")
    }
}
