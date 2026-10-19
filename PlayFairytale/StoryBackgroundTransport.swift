import Foundation
import UIKit

enum GenerationRequestContext {
    @TaskLocal static var operationID: String?
    @TaskLocal static var attemptStartedAt: Date?
}

enum StoryTransportError: LocalizedError, Equatable {
    case interrupted
    case timedOut
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .interrupted:
            return "Передача прервалась. Ваш ответ сохранён. Повторите, когда будете готовы."
        case .timedOut:
            return "Сервис не успел ответить за отведённое время. Ваш ответ сохранён — можно повторить."
        case .invalidResponse:
            return "Запрос завершился, но приложение не получило полный ответ сервера. Ваш ответ сохранён — можно повторить."
        }
    }
}

struct StoryTransferProgress: Sendable {
    enum Phase: String, Codable, Sendable {
        case queued, uploading, waitingForResponse, receiving, completed, failed
    }
    let phase: Phase
    let startedAt: Date
    let deadline: Date
}

/// URLSession owns file uploads outside the app process. Responses are journalled before delivery.
final class StoryBackgroundTransport: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = StoryBackgroundTransport()
    static let identifier = "com.example.playfairytale.generation"
    private let queue = OperationQueue()
    private let root: URL
    private let configurationOverride: URLSessionConfiguration?
    private var deadlineTimers: [String: DispatchSourceTimer] = [:]
    private var waiters: [String: [CheckedContinuation<(Data, Int), Error>]] = [:]
    private var lookupIDs: [String: UUID] = [:]
    private var backgroundCompletion: (() -> Void)?
    private var discardedIDs: Set<String> = []
    private lazy var session: URLSession = {
        let config = configurationOverride ?? URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        // Background sessions retry idle timeouts themselves. Keep this no shorter
        // than the resource ceiling; our durable per-operation deadline is stricter.
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()
    private struct Receipt: Codable {
        var taskIdentifier: Int?
        var status: Int?
        var complete = false
        var error: String?
        var errorKind: String?
        var phase: StoryTransferProgress.Phase?
        var startedAt: Date?
        var deadline: Date?
    }

    override private convenience init() {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlayFairytale/Transfers", isDirectory: true)
        self.init(rootURL: root)
    }

    // Configuration injection lets offline tests exercise the real journal and
    // delegate logic. Production always uses the durable background session.
    init(rootURL: URL, configuration: URLSessionConfiguration? = nil) {
        root = rootURL
        configurationOverride = configuration
        queue.maxConcurrentOperationCount = 1
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func connect() {
        queue.addOperation {
            self.session.getAllTasks { tasks in
                self.queue.addOperation {
                    for task in tasks {
                        guard let id = task.taskDescription, !self.isDiscarded(id),
                              let receipt = self.receipt(id), !receipt.complete else { continue }
                        let updated = self.withTiming(receipt, id: id, request: task.originalRequest)
                        do { try self.save(updated, id: id) }
                        catch { self.failWaiters(id, error: error); continue }
                        if !self.expireIfNeeded(id, receipt: updated) { self.scheduleDeadline(id, receipt: updated) }
                    }
                }
            }
        }
    }

    func progress(id: String) async -> StoryTransferProgress? {
        await withCheckedContinuation { continuation in
            queue.addOperation {
                guard !self.isDiscarded(id), let saved = self.receipt(id) else {
                    continuation.resume(returning: nil); return
                }
                let timed = self.withTiming(saved, id: id, request: nil)
                if !timed.complete {
                    // Persist migrated deadlines before exposing them, so observing
                    // progress or relaunching cannot restart the timeout budget.
                    do { try self.save(timed, id: id) }
                    catch { self.failWaiters(id, error: error) }
                    if !self.expireIfNeeded(id, receipt: timed) { self.scheduleDeadline(id, receipt: timed) }
                }
                let current = self.receipt(id) ?? timed
                continuation.resume(returning: StoryTransferProgress(
                    phase: current.phase ?? (current.complete ? (current.error == nil ? .completed : .failed) : .queued),
                    startedAt: current.startedAt ?? timed.startedAt!,
                    deadline: current.deadline ?? timed.deadline!))
            }
        }
    }

    func handleBackgroundEvents(completion: @escaping () -> Void) {
        queue.addOperation { self.backgroundCompletion = completion }
        connect()
    }

    func send(_ request: URLRequest, body: Data, id: String) async throws -> (Data, Int) {
        connect()
        // Never silently repeat a generation POST after an ambiguous interruption.
        // Only an explicit retry in StoryGeneration creates a fresh operation ID.
        return try await sendOnce(request, body: body, id: id)
    }

    /// Read a finished transfer without connecting or starting any request.
    func cachedResponse(id: String) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.addOperation {
                guard !self.isDiscarded(id), let receipt = self.receipt(id),
                      receipt.complete, receipt.error == nil,
                      let status = receipt.status, (200..<300).contains(status) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: try? Data(contentsOf: self.file(id, "response")))
            }
        }
    }

    private func sendOnce(_ request: URLRequest, body: Data, id: String) async throws -> (Data, Int) {
        return try await withCheckedThrowingContinuation { continuation in
            queue.addOperation {
                guard !self.isDiscarded(id) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let saved = self.receipt(id) {
                    let receipt = self.withTiming(saved, id: id, request: request)
                    if receipt.complete {
                        self.deliver(receipt, id: id, to: continuation)
                        return
                    }
                    if self.expireIfNeeded(id, receipt: receipt) {
                        continuation.resume(throwing: StoryTransportError.timedOut)
                        return
                    }
                }
                self.waiters[id, default: []].append(continuation)
                guard self.waiters[id]?.count == 1 else { return }
                let lookupID = UUID()
                self.lookupIDs[id] = lookupID
                self.session.getAllTasks { tasks in
                    self.queue.addOperation {
                        // Cancellation may run while getAllTasks is in flight. Never create
                        // a replacement upload after the persisted job has been discarded.
                        guard !self.isDiscarded(id) else {
                            tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() }
                            self.failWaiters(id, error: CancellationError())
                            self.removeTransferFiles(id)
                            return
                        }
                        guard self.lookupIDs[id] == lookupID, self.waiters[id]?.isEmpty == false else { return }
                        let liveTasks = tasks.filter {
                            $0.taskDescription == id && ($0.state == .running || $0.state == .suspended)
                        }
                        let savedReceipt = self.receipt(id)
                        let task = liveTasks.first { $0.taskIdentifier == savedReceipt?.taskIdentifier }
                            ?? liveTasks.first
                        if let task {
                            do {
                                var receipt = self.withTiming(savedReceipt ?? Receipt(), id: id, request: request)
                                receipt.taskIdentifier = task.taskIdentifier
                                try self.save(receipt, id: id)
                                if self.expireIfNeeded(id, receipt: receipt) { return }
                                self.scheduleDeadline(id, receipt: receipt)
                            } catch {
                                self.failWaiters(id, error: error)
                                return
                            }
                            if task.state == .suspended { task.resume() }
                            return
                        }
                        // It may have completed while getAllTasks was in flight.
                        if let receipt = self.receipt(id), receipt.complete {
                            self.finishWaiters(id, receipt: receipt)
                            return
                        }
                        if let savedReceipt, savedReceipt.taskIdentifier != nil {
                            // A missing old task may already have reached the server.
                            // Persist the interruption instead of billing a second POST.
                            self.finishFailure(id, receipt: savedReceipt, error: .interrupted)
                            return
                        }
                        do {
                            try body.write(to: self.file(id, "upload"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                            try Data().write(to: self.file(id, "response"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                            var uploadRequest = request
                            uploadRequest.httpBody = nil
                            uploadRequest.timeoutInterval = 180
                            let task = self.session.uploadTask(with: uploadRequest, fromFile: self.file(id, "upload"))
                            task.taskDescription = id
                            task.priority = URLSessionTask.highPriority
                            let receipt = self.withTiming(Receipt(taskIdentifier: task.taskIdentifier, phase: .queued), id: id, request: request)
                            do { try self.save(receipt, id: id) }
                            catch { task.cancel(); throw error }
                            self.scheduleDeadline(id, receipt: receipt)
                            task.resume()
                        } catch { self.failWaiters(id, error: error) }
                    }
                }
            }
        }
    }

    /// Only call after the story or error has been persisted.
    func discard(_ id: String) {
        queue.addOperation {
            if let receipt = self.receipt(id) {
                let diagnostic: [String: Any] = [
                    "phase": receipt.phase?.rawValue ?? "unknown",
                    "complete": receipt.complete,
                    "httpStatus": receipt.status as Any? ?? NSNull(),
                    "errorKind": receipt.errorKind as Any? ?? NSNull(),
                    "startedAt": receipt.startedAt?.timeIntervalSince1970 as Any? ?? NSNull(),
                    "finishedAt": Date().timeIntervalSince1970
                ]
                if let bytes = try? JSONSerialization.data(withJSONObject: diagnostic) {
                    try? bytes.write(to: self.file(id, "diagnostic.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
            self.discardedIDs.insert(id)
            self.cancelDeadline(id)
            // Keep a small tombstone across relaunches: delayed URLSession callbacks
            // must not recreate completed/cancelled transfers after cleanup.
            try? Data().write(to: self.file(id, "discarded"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            self.failWaiters(id, error: CancellationError())
            self.session.getAllTasks { tasks in
                self.queue.addOperation {
                    tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() }
                    self.removeTransferFiles(id)
                }
            }
        }
    }

    private func withTiming(_ original: Receipt, id: String, request: URLRequest?) -> Receipt {
        var receipt = original
        let savedDate = (try? FileManager.default.attributesOfItem(atPath: file(id, "json").path)[.creationDate]) as? Date
        let startedAt = receipt.startedAt ?? savedDate ?? Date()
        receipt.startedAt = startedAt
        let limit: TimeInterval = request?.url?.path == "/v1/responses" ? 120 : 180
        receipt.deadline = receipt.deadline ?? startedAt.addingTimeInterval(limit)
        return receipt
    }

    private func scheduleDeadline(_ id: String, receipt: Receipt) {
        guard !receipt.complete, deadlineTimers[id] == nil, let deadline = receipt.deadline else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + max(0, deadline.timeIntervalSinceNow))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.queue.addOperation {
                guard let current = self.receipt(id) else { self.cancelDeadline(id); return }
                _ = self.expireIfNeeded(id, receipt: current)
            }
        }
        deadlineTimers[id] = timer
        timer.resume()
    }
    private func cancelDeadline(_ id: String) {
        deadlineTimers.removeValue(forKey: id)?.cancel()
    }
    @discardableResult
    private func expireIfNeeded(_ id: String, receipt: Receipt) -> Bool {
        guard !receipt.complete, let deadline = receipt.deadline, Date() >= deadline else { return false }
        finishFailure(id, receipt: receipt, error: .timedOut)
        return true
    }
    private func finishFailure(_ id: String, receipt: Receipt, error: StoryTransportError) {
        var result = receipt
        result.complete = true
        result.error = error.localizedDescription
        switch error {
        case .timedOut: result.errorKind = "timedOut"
        case .interrupted: result.errorKind = "interrupted"
        case .invalidResponse: result.errorKind = "invalidResponse"
        }
        result.phase = .failed
        cancelDeadline(id)
        do { try save(result, id: id); finishWaiters(id, receipt: result) }
        catch { failWaiters(id, error: error) }
        session.getAllTasks { tasks in
            self.queue.addOperation { tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
        }
    }

    private func file(_ id: String, _ suffix: String) -> URL { root.appendingPathComponent("\(id).\(suffix)") }
    private func isDiscarded(_ id: String) -> Bool {
        if discardedIDs.contains(id) { return true }
        if FileManager.default.fileExists(atPath: file(id, "discarded").path) {
            discardedIDs.insert(id)
            return true
        }
        return false
    }
    private func removeTransferFiles(_ id: String) {
        for suffix in ["upload", "response", "json"] {
            try? FileManager.default.removeItem(at: file(id, suffix))
        }
    }
    private func receipt(_ id: String) -> Receipt? {
        guard let data = try? Data(contentsOf: file(id, "json")) else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }
    private func currentReceipt(for task: URLSessionTask, id: String) -> Receipt? {
        var result = receipt(id) ?? Receipt()
        guard !result.complete else { return nil }
        if let currentTask = result.taskIdentifier, currentTask != task.taskIdentifier { return nil }
        result.taskIdentifier = task.taskIdentifier
        return result
    }
    private func save(_ receipt: Receipt, id: String) throws {
        try JSONEncoder().encode(receipt).write(to: file(id, "json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func deliver(_ receipt: Receipt, id: String, to continuation: CheckedContinuation<(Data, Int), Error>) {
        if receipt.errorKind == "timedOut" {
            continuation.resume(throwing: StoryTransportError.timedOut)
        } else if receipt.errorKind == "interrupted" {
            continuation.resume(throwing: StoryTransportError.interrupted)
        } else if receipt.errorKind == "invalidResponse" {
            continuation.resume(throwing: StoryTransportError.invalidResponse)
        } else if let error = receipt.error {
            continuation.resume(throwing: NSError(domain: "StoryTransfer", code: 1, userInfo: [NSLocalizedDescriptionKey: error]))
        } else if let status = receipt.status, let data = try? Data(contentsOf: file(id, "response")) {
            continuation.resume(returning: (data, status))
        } else { continuation.resume(throwing: StoryTransportError.invalidResponse) }
    }
    private func finishWaiters(_ id: String, receipt: Receipt) {
        cancelDeadline(id)
        lookupIDs.removeValue(forKey: id)
        let pending = waiters.removeValue(forKey: id) ?? []
        pending.forEach { deliver(receipt, id: id, to: $0) }
    }
    private func failWaiters(_ id: String, error: Error) {
        lookupIDs.removeValue(forKey: id)
        let pending = waiters.removeValue(forKey: id) ?? []
        pending.forEach { $0.resume(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription, !isDiscarded(id),
              var receipt = currentReceipt(for: task, id: id) else { return }
        let phase: StoryTransferProgress.Phase = totalBytesExpectedToSend > 0 && totalBytesSent >= totalBytesExpectedToSend ? .waitingForResponse : .uploading
        guard receipt.phase != phase else { return }
        receipt.phase = phase
        do { try save(receipt, id: id) }
        catch { failWaiters(id, error: error); task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let id = dataTask.taskDescription, let status = (response as? HTTPURLResponse)?.statusCode else {
            completionHandler(.cancel); return
        }
        guard !isDiscarded(id) else { completionHandler(.cancel); return }
        guard var result = currentReceipt(for: dataTask, id: id) else { completionHandler(.cancel); return }
        do {
            try Data().write(to: file(id, "response"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            result.status = status
            result.phase = .receiving
            result.complete = false
            result.error = nil
            try save(result, id: id)
            completionHandler(.allow)
        } catch { failWaiters(id, error: error); completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let id = dataTask.taskDescription else { return }
        guard !isDiscarded(id) else { dataTask.cancel(); return }
        guard var result = currentReceipt(for: dataTask, id: id) else { return }
        do {
            // Upload tasks also expose metadata directly on the task. Preserve
            // it even if iOS did not deliver a separate response callback.
            if result.status == nil { result.status = (dataTask.response as? HTTPURLResponse)?.statusCode }
            if result.phase != .receiving || receipt(id)?.status != result.status {
                result.phase = .receiving
                try save(result, id: id)
            }
            if !FileManager.default.fileExists(atPath: file(id, "response").path) {
                try Data().write(to: file(id, "response"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            let handle = try FileHandle(forWritingTo: file(id, "response"))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch { failWaiters(id, error: error); dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        guard !isDiscarded(id) else { removeTransferFiles(id); return }
        guard var result = currentReceipt(for: task, id: id) else { return }
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finishFailure(id, receipt: result, error: .interrupted)
                return
            }
            if (error as NSError).code == NSURLErrorTimedOut {
                finishFailure(id, receipt: result, error: .timedOut)
                return
            }
            result.error = error.localizedDescription
        }
        if result.status == nil { result.status = (task.response as? HTTPURLResponse)?.statusCode }
        if error == nil {
            let responseSize = (try? FileManager.default.attributesOfItem(atPath: file(id, "response").path)[.size]) as? NSNumber
            guard let status = result.status,
                  !(200..<300).contains(status) || (responseSize?.intValue ?? 0) > 0 else {
                finishFailure(id, receipt: result, error: .invalidResponse)
                return
            }
        }
        result.complete = true
        result.phase = error == nil ? .completed : .failed
        do { try save(result, id: id); finishWaiters(id, receipt: result) }
        catch { failWaiters(id, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completion = backgroundCompletion
        backgroundCompletion = nil
        DispatchQueue.main.async { completion?() }
    }
}

final class StoryAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        StoryBackgroundTransport.shared.connect()
        return true
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == StoryBackgroundTransport.identifier else { completionHandler(); return }
        StoryBackgroundTransport.shared.handleBackgroundEvents(completion: completionHandler)
        Task { @MainActor in StoryGeneration.shared.resume() }
    }
}
