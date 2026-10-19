import Foundation

enum StoryAIError: Error { case invalidResponse }

private final class OfflineProtocol: URLProtocol {
    static let lock = NSLock()
    static var starts = 0
    static var stops = 0
    static var pending: [OfflineProtocol] = []
    static func counts() -> (Int, Int) {
        lock.lock(); defer { lock.unlock() }
        return (starts, stops)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.starts += 1
        Self.pending.append(self)
        Self.lock.unlock()
    }
    override func stopLoading() {
        Self.lock.lock(); Self.stops += 1; Self.lock.unlock()
    }
    static func succeed() {
        lock.lock(); let instances = pending; pending.removeAll(); lock.unlock()
        for item in instances {
            item.client?.urlProtocol(item, didReceive: HTTPURLResponse(url: item.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            item.client?.urlProtocol(item, didLoad: Data("{\"ok\":true}".utf8))
            item.client?.urlProtocolDidFinishLoading(item)
        }
    }
}

private struct Failure: Error, CustomStringConvertible { let description: String }

private final class CompletionTask: URLSessionDataTask, @unchecked Sendable {
    let testID: String
    let testStatus: Int?
    init(id: String, status: Int?) { testID = id; testStatus = status; super.init() }
    override var taskIdentifier: Int { 999 }
    override var taskDescription: String? { get { testID } set {} }
    override var response: URLResponse? {
        testStatus.map { HTTPURLResponse(url: URL(string: "https://offline.invalid/v1/responses")!, statusCode: $0, httpVersion: nil, headerFields: nil)! }
    }
    override func cancel() {}
}

@main
struct StoryTransportChecks {
    static var count = 0
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        count += 1
        if try !condition() { throw Failure(description: message) }
    }
    static func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StoryTransportChecks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func transport(_ root: URL) -> StoryBackgroundTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineProtocol.self]
        return StoryBackgroundTransport(rootURL: root, configuration: config)
    }
    static func request(_ path: String = "/v1/responses") -> URLRequest {
        var request = URLRequest(url: URL(string: "https://offline.invalid" + path)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 1
        return request
    }
    static func seed(_ root: URL, id: String, complete: Bool, deadline: Date, errorKind: String? = nil) throws {
        var receipt: [String: Any] = ["taskIdentifier": 999, "complete": complete,
            "startedAt": Date().addingTimeInterval(-10).timeIntervalSinceReferenceDate,
            "deadline": deadline.timeIntervalSinceReferenceDate,
            "phase": complete ? "completed" : "waitingForResponse"]
        if complete { receipt["status"] = 200 }
        if let errorKind { receipt["errorKind"] = errorKind; receipt["error"] = "Recorded error"; receipt["phase"] = "failed" }
        try JSONSerialization.data(withJSONObject: receipt).write(to: root.appendingPathComponent(id + ".json"))
        try Data("saved-response".utf8).write(to: root.appendingPathComponent(id + ".response"))
    }
    static func recorded(_ root: URL, id: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(id + ".json"))) as! [String: Any]
    }
    static func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw Failure(description: "Timed out waiting for offline callback")
    }
    static func main() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = transport(root)
        let body = Data("{}".utf8)

        // Expired pending jobs return a durable typed error and never replay POST.
        try seed(root, id: "expired", complete: false, deadline: Date().addingTimeInterval(-1))
        do { _ = try await transport.send(request(), body: body, id: "expired"); throw Failure(description: "Expired pending request should fail") }
        catch StoryTransportError.timedOut { count += 1 }
        try check(OfflineProtocol.counts().0 == 0, "Deadline recovery must not start a network request")
        try check(try recorded(root, id: "expired")["errorKind"] as? String == "timedOut", "Timeout must persist as timeout")
        let completionSession = URLSession(configuration: .ephemeral)
        transport.urlSession(completionSession, task: CompletionTask(id: "expired", status: 200), didCompleteWithError: nil)
        try check(try recorded(root, id: "expired")["errorKind"] as? String == "timedOut", "Late completion must never overwrite persisted timeout")
        let timeoutProgress = await transport.progress(id: "expired")
        try check(timeoutProgress?.phase == .failed, "Expired progress must show failure")
        do { _ = try await transport.send(request(), body: body, id: "expired"); throw Failure(description: "Timeout retry with same ID must stay failed") }
        catch StoryTransportError.timedOut { count += 1 }

        // A completed response remains readable even beyond the deadline, including legacy receipts.
        try seed(root, id: "complete", complete: true, deadline: Date().addingTimeInterval(-60))
        let completed = try await transport.send(request(), body: body, id: "complete")
        try check(completed.0 == Data("saved-response".utf8) && completed.1 == 200, "Completed receipt must survive elapsed deadline")
        try Data("{\"taskIdentifier\":3,\"status\":200,\"complete\":true}".utf8).write(to: root.appendingPathComponent("legacy.json"))
        try Data("legacy".utf8).write(to: root.appendingPathComponent("legacy.response"))
        let legacy = try await transport.send(request(), body: body, id: "legacy")
        try check(legacy.0 == Data("legacy".utf8), "Legacy completed receipt must decode")
        try check(OfflineProtocol.counts().0 == 0, "Cached responses must not send any POST")
        let localOnly = await transport.cachedResponse(id: "complete")
        let missingLocal = await transport.cachedResponse(id: "missing-local")
        try check(localOnly == completed.0 && missingLocal == nil, "Local recovery reads completed bytes and never creates a missing request")
        try check(OfflineProtocol.counts().0 == 0, "Reading the recovery cache never connects to the API")

        // Missing old daemon task is ambiguous, so it requires explicit new-id retry.
        try seed(root, id: "orphan", complete: false, deadline: Date().addingTimeInterval(60))
        do { _ = try await transport.send(request(), body: body, id: "orphan"); throw Failure(description: "Orphan should not silently recreate task") }
        catch StoryTransportError.interrupted { count += 1 }
        try check(OfflineProtocol.counts().0 == 0, "Missing task must not be replayed automatically")
        try check(try recorded(root, id: "orphan")["errorKind"] as? String == "interrupted", "Ambiguous interruption must be durable")

        // Some iOS upload completions omit the response-delegate callback. Read
        // HTTP status from task.response, preserve bytes and classify absent data.
        let dummySession = URLSession(configuration: .ephemeral)
        try seed(root, id: "status-fallback", complete: false, deadline: Date().addingTimeInterval(60))
        try Data().write(to: root.appendingPathComponent("status-fallback.response"))
        let upload = CompletionTask(id: "status-fallback", status: 200)
        transport.urlSession(dummySession, dataTask: upload, didReceive: Data("first-".utf8))
        transport.urlSession(dummySession, dataTask: upload, didReceive: Data("second".utf8))
        transport.urlSession(dummySession, task: upload, didCompleteWithError: nil)
        let fallback = try await transport.send(request(), body: body, id: "status-fallback")
        try check(fallback.1 == 200 && fallback.0 == Data("first-second".utf8), "Data and completion without header callback must recover status and preserve every byte")
        try Data("{\"taskIdentifier\":999,\"complete\":true}".utf8).write(to: root.appendingPathComponent("legacy-no-status.json"))
        try Data("{\"text\":\"Полный ответ\"}".utf8).write(to: root.appendingPathComponent("legacy-no-status.response"))
        do { _ = try await transport.send(request(), body: body, id: "legacy-no-status"); throw Failure(description: "Legacy body without HTTP status must not imply200") }
        catch StoryTransportError.invalidResponse { count += 1 }
        try seed(root, id: "empty", complete: false, deadline: Date().addingTimeInterval(60))
        try Data().write(to: root.appendingPathComponent("empty.response"))
        transport.urlSession(dummySession, task: CompletionTask(id: "empty", status: 200), didCompleteWithError: nil)
        do { _ = try await transport.send(request(), body: body, id: "empty"); throw Failure(description: "Empty response must not become success") }
        catch StoryTransportError.invalidResponse { count += 1 }
        try seed(root, id: "no-status", complete: false, deadline: Date().addingTimeInterval(60))
        transport.urlSession(dummySession, task: CompletionTask(id: "no-status", status: nil), didCompleteWithError: nil)
        do { _ = try await transport.send(request(), body: body, id: "no-status"); throw Failure(description: "Missing status must not become success") }
        catch StoryTransportError.invalidResponse { count += 1 }
        try check(try recorded(root, id: "no-status")["errorKind"] as? String == "invalidResponse", "No-status response must persist accurate cause, not network failure")
        try check(OfflineProtocol.counts().0 == 0, "Response problems must not auto repeat generation")

        // Observing pending work arms a real timer; no polling is used to trigger expiry.
        try seed(root, id: "timer", complete: false, deadline: Date().addingTimeInterval(0.08))
        let armed = await transport.progress(id: "timer")
        try check(armed?.phase == .waitingForResponse, "Persisted actual phase must be exposed")
        try await Task.sleep(nanoseconds: 200_000_000)
        try check(try recorded(root, id: "timer")["errorKind"] as? String == "timedOut", "Timer must expire pending work without UI polling")

        // Concurrent callers attach to one operation, then receive the exact same persisted response.
        let first = Task { try await transport.send(request(), body: body, id: "live") }
        let second = Task { try await transport.send(request(), body: body, id: "live") }
        try await eventually { OfflineProtocol.counts().0 == 1 }
        let live = await transport.progress(id: "live")
        try check(live != nil, "Live request must have persisted progress")
        try check(abs((live!.deadline.timeIntervalSince(live!.startedAt)) - 120) < 0.01, "Text operation must get a 120-second total deadline")
        OfflineProtocol.succeed()
        let a = try await first.value
        let b = try await second.value
        try check(a.0 == b.0 && a.1 == 200, "Concurrent waiters must receive the same response")
        try check(OfflineProtocol.counts().0 == 1, "Concurrent callers must create only one request")
        let done = await transport.progress(id: "live")
        try check(done?.phase == .completed, "Successful receipt must show completed phase")
        let cached = try await transport.send(request(), body: body, id: "live")
        try check(cached.0 == a.0 && OfflineProtocol.counts().0 == 1, "Completed operation must not be billed again")

        // Explicit cancellation persists a tombstone, cancels HTTP, and rejects reuse.
        let cancelled = Task { try await transport.send(request("/v1/images/generations"), body: body, id: "cancelled") }
        try await eventually { OfflineProtocol.counts().0 == 2 }
        let image = await transport.progress(id: "cancelled")
        try check(abs(image!.deadline.timeIntervalSince(image!.startedAt) - 180) < 0.01, "Image operation must get a 180-second total deadline")
        transport.discard("cancelled")
        do { _ = try await cancelled.value; throw Failure(description: "Cancellation should stop waiter") }
        catch is CancellationError { count += 1 }
        try await eventually { OfflineProtocol.counts().1 > 0 }
        try check(FileManager.default.fileExists(atPath: root.appendingPathComponent("cancelled.discarded").path), "Cancellation tombstone must persist")
        do { _ = try await transport.send(request(), body: body, id: "cancelled"); throw Failure(description: "Discarded operation must stay cancelled") }
        catch is CancellationError { count += 1 }
        try check(OfflineProtocol.counts().0 == 2, "Cancelled operation must not restart")
        let discardedProgress = await transport.progress(id: "cancelled")
        try check(discardedProgress == nil, "Discarded progress must be absent")
        let cancelledCache = await transport.cachedResponse(id: "cancelled")
        try check(cancelledCache == nil, "Cancelled requests cannot be recovered from cache")
        print("PASS: \(count) transport checks. Production receipt/delegate/deadline logic with offline URLProtocol; no API, phone or iOS daemon scheduling exercised.")
    }
}
