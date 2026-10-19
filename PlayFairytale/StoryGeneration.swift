import Foundation
import SwiftUI

struct GenerationJob: Codable, Identifiable {
    enum Kind: String, Codable { case newStory, discovery, build, middle, ending, image }
    var id = UUID()
    let kind: Kind
    var snapshot: StorySession?
    var idea: String?
    var castPhotoFilename: String?
    var previousStories: [StorySession]?
    var imageStage: ImageStage?
    var errorMessage: String?
    var resumeRemoteResponse: Bool?
    var createdAt = Date()
    var attemptStartedAt: Date?
    var suspendedAt: Date?
    var illustrationPhase: String?

    var operationIDs: [String] {
        let root = id.uuidString
        return kind == .image ? [root, root + "-art", root + "-draw-0", root + "-check-0", root + "-draw-1", root + "-check-1"] : [root]
    }

    var illustrationMessage: String {
        if kind == .image && attemptStartedAt == nil { return "Сначала завершаем предыдущий рисунок…" }
        switch illustrationPhase {
        case "preparing": return "Вспоминаем, как выглядят герои…"
        case "checking": return "Проверяем героев и их одежду…"
        case "correcting": return "Исправляем детали рисунка…"
        default: return "Рисуем этот момент истории…"
        }
    }

    var message: String {
        switch kind {
        case .newStory: return "Придумываем ваше приключение…"
        case .discovery: return "Вплетаем ваши находки в сказку…"
        case .build: return "Герои продолжают приключение…"
        case .middle: return "Пишем продолжение…"
        case .ending: return "Создаём ваш финал…"
        case .image: return "Рисуем новый момент…"
        }
    }

    func matches(_ current: StorySession) -> Bool {
        guard let original = snapshot, original.id == current.id,
              original.castPhotoFilename == current.castPhotoFilename,
              original.plan.castRoster == current.plan.castRoster,
              original.plan.visualCharacter == current.plan.visualCharacter else { return false }
        let stage = imageStage ?? (kind == .discovery ? .found : kind == .ending ? .ending : .middle)
        if kind == .image {
            guard scene(original, stage) == scene(current, stage) else { return false }
        }
        if stage == .opening { return true }
        guard original.routeIndex == current.routeIndex else { return false }
        if stage == .search { return true }
        guard original.foundItems == current.foundItems,
              original.foundPhotoFilename == current.foundPhotoFilename else { return false }
        if stage == .found || stage == .build { return true }
        guard original.discoveryBeat == current.discoveryBeat,
              original.construction == current.construction,
              original.constructionPhotoFilename == current.constructionPhotoFilename else { return false }
        if stage != .ending { return true }
        return original.buildBeat == current.buildBeat && original.middleNarration == current.middleNarration
            && original.endingChoiceIndex == current.endingChoiceIndex
            && original.finalResponse == current.finalResponse && original.childLine == current.childLine
            && original.endingIdea == current.endingIdea
    }
    private func scene(_ story: StorySession, _ stage: ImageStage) -> String {
        switch stage {
        case .opening: return story.plan.openingScene
        case .search: return story.searchSceneText
        case .found: return story.discoveryBeat?.foundScene ?? story.plan.foundScene ?? ""
        case .build: return story.discoveryBeat?.buildScene ?? story.plan.buildScene ?? ""
        case .middle: return (story.buildBeat?.middleScene ?? story.plan.middleScene ?? "") + story.middleNarration
        case .play: return (story.buildBeat?.playScene ?? story.plan.playScene ?? "") + story.playNarrationText
        case .ending: return (story.finalSceneOverride ?? story.plan.finalScene ?? "") + story.endingNarration
        }
    }

}

struct StorySavedState: Codable {
    let activeID: UUID?
    let castDraft: String
    let draftID: UUID
    let jobs: [GenerationJob]
    let castPhotoDraftFilename: String?
}

@MainActor
final class StoryGeneration: ObservableObject {
    enum StartResult: Equatable {
        case started
        case alreadyRunning
        case failed(String)
    }

    static let shared = StoryGeneration(store: .shared)
    private let store: StoryStore
    private var running: [UUID: UUID] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var watchdog: Task<Void, Never>?
    private var isSuspended = false

    private func waitLimit(_ job: GenerationJob) -> TimeInterval { job.kind == .image ? 480 : 300 }
    private func expired(_ job: GenerationJob, now: Date) -> Bool {
        if job.kind == .image && job.attemptStartedAt == nil { return false } // queued, not started
        return now.timeIntervalSince(job.attemptStartedAt ?? job.createdAt) >= waitLimit(job)
    }
    private func waitFailure(_ job: GenerationJob) -> String {
        job.kind == .image
            ? "Не удалось закончить рисунок и проверку героев. Можно повторить; прежняя картинка сохранена."
            : "Сказка не получена за 5 минут. Рассказ и фото сохранены. Можно проверить результат или повторить."
    }

    init(store: StoryStore) { self.store = store }

    var busyJob: GenerationJob? { store.jobs.first { $0.errorMessage == nil && $0.kind != .image && !expired($0, now: Date()) } }
    var busyMessage: String? { busyJob?.message }
    var failures: [GenerationJob] {
        store.jobs.compactMap { job in
            if job.errorMessage != nil { return job }
            guard expired(job, now: Date()) else { return nil }
            var paused = job
            paused.errorMessage = waitFailure(job)
            paused.resumeRemoteResponse = StoryResponsePolling.canResume(job.id.uuidString, includeCompleted: true)
            return paused
        }
    }

    @discardableResult
    func start(idea: String, castPhotoFilename: String? = nil) -> StartResult {
        let trimmed = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = trimmed.isEmpty && castPhotoFilename != nil
            ? "Участники на фото отправляются вместе в сказочное приключение." : trimmed
        guard !input.isEmpty else {
            return .failed("Расскажите голосом или напишите, кого пригласить в сказку.")
        }
        if store.jobs.contains(where: { $0.kind == .newStory && $0.errorMessage == nil }) {
            // A restored job may not yet have a running Task in this process.
            resume()
            return .alreadyRunning
        }
        let failedAttempts = store.jobs.filter { $0.kind == .newStory && $0.errorMessage != nil }
        if let previous = failedAttempts.first(where: { ($0.idea ?? "") == input && $0.castPhotoFilename == castPhotoFilename && canResumeRemote($0) }) {
            return retry(previous)
        }
        let job = GenerationJob(kind: .newStory, idea: input, castPhotoFilename: castPhotoFilename, previousStories: Array(store.stories.prefix(8)))
        // Keep the previous attempt until the complete latest draft is durable.
        guard store.enqueue(job) else {
            return .failed(store.storageError ?? "Не удалось сохранить задание. Попробуйте ещё раз.")
        }
        for failed in failedAttempts { cancel(failed) }
        resume()
        return .started
    }
    func enqueue(_ kind: GenerationJob.Kind, story: StorySession) {
        guard !store.jobs.contains(where: { $0.kind == kind && $0.matches(story) }) else { return }
        submit(GenerationJob(kind: kind, snapshot: story))
    }
    func image(_ stage: ImageStage, story: StorySession) {
        guard store.image(for: story, stage: stage) == nil,
              !store.jobs.contains(where: { $0.kind == .image && $0.imageStage == stage && $0.matches(story) }) else { return }
        submit(GenerationJob(kind: .image, snapshot: story, imageStage: stage))
    }
    /// An explicit replacement keeps the visible image until saveImage commits
    /// the new file and manifest together. Merely viewing a card never redraws it.
    @discardableResult
    func redrawImage(_ stage: ImageStage, story: StorySession) -> StartResult {
        let replacement = GenerationJob(kind: .image, snapshot: story, imageStage: stage)
        guard let current = store.stories.first(where: { $0.id == story.id }), replacement.matches(current) else {
            return .failed("Этот этап сказки изменился. Откройте его заново и повторите перерисовку.")
        }
        let matching = store.jobs.filter { $0.kind == .image && $0.imageStage == stage && $0.matches(story) }
        if matching.contains(where: { $0.errorMessage == nil }) {
            resume()
            return .alreadyRunning
        }
        guard store.enqueue(replacement) else {
            return .failed(store.storageError ?? "Не удалось сохранить задание на перерисовку. Попробуйте ещё раз.")
        }
        // Failed requests remain retryable if persisting the new job failed.
        for failed in matching { cancel(failed) }
        resume()
        return .started
    }

    func isImagePending(_ stage: ImageStage, story: StorySession) -> Bool {
        store.jobs.contains { $0.kind == .image && $0.imageStage == stage && $0.matches(story) && $0.errorMessage == nil }
    }
    func imageMessage(_ stage: ImageStage, story: StorySession) -> String {
        store.jobs.first { $0.kind == .image && $0.imageStage == stage && $0.matches(story) && $0.errorMessage == nil }?.illustrationMessage ?? "Рисуем этот момент истории…"
    }
    private func submit(_ job: GenerationJob) {
        guard store.enqueue(job) else { return }
        resume()
    }

    func resume() {
        guard !isSuspended else { return }
        expireStalledJobs()
        var activeImageStories = Set(store.jobs.filter { $0.kind == .image && running[$0.id] != nil }.compactMap { $0.snapshot?.id })
        for queued in store.jobs where (queued.errorMessage == nil || isLegacyRejectedImage(queued)) && queued.suspendedAt == nil && running[queued.id] == nil {
            var job = queued
            if job.kind == .image, let storyID = job.snapshot?.id {
                // First verified appearances must be pinned before later scenes
                // of the same story are rendered. Other stories remain independent.
                guard activeImageStories.insert(storyID).inserted else { continue }
                if job.attemptStartedAt == nil && !isLegacyRejectedImage(job) {
                    guard store.resumeJob(job.id), let saved = store.jobs.first(where: { $0.id == job.id }) else { continue }
                    job = saved
                }
            }
            let attempt = UUID()
            running[job.id] = attempt
            if isLegacyRejectedImage(job) {
                tasks[job.id] = Task { await restoreRejectedImage(job, attempt: attempt) }
            } else {
                tasks[job.id] = Task { await run(job, attempt: attempt) }
            }
        }
        if watchdog == nil && !running.isEmpty {
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self else { return }
                    self.expireStalledJobs()
                    if self.running.isEmpty { self.watchdog = nil; return }
                }
            }
        }
    }

    /// iOS can suspend an ordinary GET while the server keeps generating. Drop
    /// only the local waiter; the operation ID, background upload and server job
    /// survive. A cancelled waiter's eventual callback cannot commit a story.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        store.suspendJobs(Set(store.jobs.filter { $0.errorMessage == nil }.map(\.id)))
        running.removeAll()
        let previous = Array(tasks.values)
        tasks.removeAll()
        previous.forEach { $0.cancel() }
        watchdog?.cancel()
        watchdog = nil
    }

    /// Foreground entry also covers a process killed while suspended. Refresh
    /// the local retrieval attempt, keeping the original generation identity.
    /// A known old server ID gets one real check before being declared expired.
    func resumeAfterBackground() {
        isSuspended = false
        for job in store.jobs where job.errorMessage == nil && running[job.id] == nil {
            let hasRemote = job.kind != .image && StoryResponsePolling.canResume(job.id.uuidString, includeCompleted: true)
            if job.suspendedAt != nil || (expired(job, now: Date()) && hasRemote) {
                guard store.resumeJob(job.id, startAttempt: job.kind != .image || job.attemptStartedAt != nil) else { continue }
            }
        }
        resume()
    }

    /// Bound active waiting. A suspended job resumes by retrieving its original
    /// server response, never by submitting a replacement generation.
    func expireStalledJobs(now: Date = Date()) {
        guard !isSuspended else { return }
        for job in store.jobs where job.errorMessage == nil && job.suspendedAt == nil && expired(job, now: now) {
            let recoverable = StoryResponsePolling.canResume(job.id.uuidString, includeCompleted: true)
            store.setJobError(job.id, waitFailure(job), resumeRemoteResponse: recoverable)
            running.removeValue(forKey: job.id)
            tasks.removeValue(forKey: job.id)?.cancel()
        }
    }

    private func attemptIsCurrent(_ job: GenerationJob, _ attempt: UUID) -> Bool {
        running[job.id] == attempt && store.jobs.contains { $0.id == job.id && $0.errorMessage == nil } && !expired(job, now: Date())
    }
    @discardableResult
    func retry(_ job: GenerationJob) -> StartResult {
        if running[job.id] != nil && store.jobs.contains(where: { $0.id == job.id && $0.errorMessage == nil }) {
            return .alreadyRunning
        }
        if canResumeRemote(job), store.jobs.contains(where: { $0.id == job.id }) {
            guard store.resumeJob(job.id) else {
                return .failed(store.storageError ?? "Не удалось сохранить продолжение ожидания.")
            }
            resume()
            return .started
        }
        if job.kind == .newStory { return start(idea: job.idea ?? store.castDraft, castPhotoFilename: job.castPhotoFilename) }
        if job.kind == .image, let stage = job.imageStage, let story = job.snapshot {
            return redrawImage(stage, story: story)
        }
        // A fresh transport identity prevents a cancelled old task touching the retry's files.
        var replacement = job
        replacement.id = UUID()
        replacement.errorMessage = nil
        replacement.createdAt = Date()
        replacement.attemptStartedAt = nil
        replacement.suspendedAt = nil
        guard store.enqueue(replacement) else {
            return .failed(store.storageError ?? "Не удалось сохранить повторное задание.")
        }
        cancel(job)
        resume()
        return .started
    }
    func cancel(_ job: GenerationJob) {
        guard store.removeJob(job.id) else { return }
        running.removeValue(forKey: job.id)
        tasks.removeValue(forKey: job.id)?.cancel()
        job.operationIDs.forEach { StoryBackgroundTransport.shared.discard($0) }
        if job.kind != .image {
            Task { await StoryAI.cancelRemoteResponse(id: job.id.uuidString) }
        }
    }

    func canResumeRemote(_ job: GenerationJob) -> Bool {
        job.kind != .image && job.resumeRemoteResponse == true
    }

    private func current(_ job: GenerationJob, attempt: UUID) -> StorySession? {
        guard attemptIsCurrent(job, attempt),
              let id = job.snapshot?.id,
              let story = store.stories.first(where: { $0.id == id }), job.matches(story) else { return nil }
        return story
    }

    private func run(_ job: GenerationJob, attempt: UUID) async {
        defer {
            if running[job.id] == attempt {
                running.removeValue(forKey: job.id)
                tasks.removeValue(forKey: job.id)
            }
            expireStalledJobs()
            // If persisting completion/error failed, leave this job for an
            // explicit recovery. Do not spin on the same cached answer while
            // the disk is full. Otherwise advance the queued illustrations.
            if !store.jobs.contains(where: { $0.id == job.id && $0.errorMessage == nil }) { resume() }
        }
        do {
            try await GenerationRequestContext.$operationID.withValue(job.id.uuidString) {
                try await GenerationRequestContext.$attemptStartedAt.withValue(job.attemptStartedAt ?? job.createdAt) {
                if job.kind == .newStory {
                    if !store.stories.contains(where: { $0.id == job.id }) {
                        let castPhotoData: Data?
                        if let filename = job.castPhotoFilename {
                            guard let data = StoryPhotoStorage.data(filename: filename), !data.isEmpty else {
                                throw StoryPersistenceError.missingCastPhoto
                            }
                            castPhotoData = data
                        } else { castPhotoData = nil }
                        let plan = try await StoryAI.createPlan(previousStories: job.previousStories ?? [], idea: job.idea ?? "", mascotStory: false, castPhotoData: castPhotoData)
                        guard attemptIsCurrent(job, attempt) else { return }
                        guard store.start(plan, mascotStory: false, initialIdea: job.idea, castPhotoFilename: job.castPhotoFilename, id: job.id) else { throw StoryPersistenceError.save }
                    }
                    if let story = store.stories.first(where: { $0.id == job.id }) { image(.opening, story: story) }
                    return
                }
                guard let snapshot = job.snapshot, current(job, attempt: attempt) != nil else { return }
                switch job.kind {
                case .newStory: break
                case .discovery:
                    let beat = try await StoryAI.afterDiscovery(for: snapshot, photoData: snapshot.foundPhotoFilename.flatMap { StoryPhotoStorage.data(filename: $0) })
                    guard let latest = current(job, attempt: attempt) else { return }
                    guard store.updateStory(latest.id, { story in
                        let wasApplied = story.discoveryBeat != nil
                        story.discoveryBeat = beat
                        if !wasApplied && story.step == snapshot.step { story.step = .found }
                    }) else { throw StoryPersistenceError.save }
                    if let latest = current(job, attempt: attempt) { image(.found, story: latest) }
                case .build:
                    let beat = try await StoryAI.afterBuilding(for: snapshot, photoData: snapshot.constructionPhotoFilename.flatMap { StoryPhotoStorage.data(filename: $0) })
                    guard let latest = current(job, attempt: attempt) else { return }
                    guard store.updateStory(latest.id, { story in
                        let wasApplied = story.buildBeat != nil
                        story.buildBeat = beat
                        story.middleNarration = beat.middleNarration
                        if !wasApplied && story.step == snapshot.step { story.step = .reveal }
                    }) else { throw StoryPersistenceError.save }
                    if let latest = current(job, attempt: attempt) { image(.middle, story: latest) }
                case .middle:
                    let text = try await StoryAI.middle(for: snapshot)
                    guard let latest = current(job, attempt: attempt) else { return }
                    guard store.updateStory(latest.id, { $0.middleNarration = text }) else { throw StoryPersistenceError.save }
                    if let latest = current(job, attempt: attempt) { image(.middle, story: latest) }
                case .ending:
                    let beat = try await StoryAI.endingBeat(for: snapshot)
                    guard let latest = current(job, attempt: attempt) else { return }
                    guard store.updateStory(latest.id, {
                        $0.endingNarration = beat.narration
                        $0.finalSceneOverride = beat.finalScene
                        $0.endingFacts = beat.userFacts
                        $0.completedAt = $0.completedAt ?? Date()
                    }) else { throw StoryPersistenceError.save }
                    if let latest = current(job, attempt: attempt) { image(.ending, story: latest) }
                case .image:
                    guard let stage = job.imageStage else { return }
                    try await illustrate(job, stage: stage, attempt: attempt)
                }
                }
            }
            guard attemptIsCurrent(job, attempt) else { return }
            if store.removeJob(job.id) {
                job.operationIDs.forEach { StoryBackgroundTransport.shared.discard($0) }
                await StoryAI.finishRemoteResponse(id: job.id.uuidString)
            }
        } catch {
            guard attemptIsCurrent(job, attempt) else { return }
            let recoverable = StoryResponsePolling.canResume(job.id.uuidString, includeCompleted: error is StoryPersistenceError)
            store.setJobError(job.id, error.localizedDescription, resumeRemoteResponse: recoverable)
        }
    }

    private func illustrate(_ job: GenerationJob, stage: ImageStage, attempt: UUID) async throws {
        guard var story = current(job, attempt: attempt) else { return }
        let root = job.id.uuidString
        let direction: StoryArtDirection
        if let saved = story.artDirections?[stage.rawValue] {
            direction = saved
        } else {
            store.setIllustrationPhase(job.id, "preparing")
            direction = try await GenerationRequestContext.$operationID.withValue(root + "-art") {
                try await StoryAI.prepareArtDirection(for: story, stage: stage)
            }
            guard let latest = current(job, attempt: attempt) else { return }
            guard let passports = StoryArtRules.merged(direction, with: latest.characterPassports ?? [], initialCast: latest.plan.castRoster ?? []) else { throw StoryAIError.invalidResponse }
            guard store.updateStory(latest.id, {
                $0.characterPassports = passports
                var directions = $0.artDirections ?? [:]
                directions[stage.rawValue] = direction
                $0.artDirections = directions
            }) else { throw StoryPersistenceError.save }
        }
        guard let latest = current(job, attempt: attempt) else { return }
        story = latest
        let references = try store.imageReferences(for: story, direction: direction)
        var rejected: Data?
        var correction: String?
        for draw in 0...1 {
            guard current(job, attempt: attempt) != nil else { return }
            store.setIllustrationPhase(job.id, draw == 0 ? "drawing" : "correcting")
            let image: Data
            do {
                image = try await GenerationRequestContext.$operationID.withValue(root + "-draw-\(draw)") {
                    try await StoryAI.image(for: story, stage: stage, direction: direction, references: references, correction: correction, rejectedImage: rejected)
                }
            } catch {
                guard current(job, attempt: attempt) != nil else { return }
                // An optional correction cannot hide an already finished image.
                guard let rejected else { throw error }
                try store.saveImage(rejected, stage: stage, sessionID: story.id)
                return
            }
            guard current(job, attempt: attempt) != nil else { return }
            store.setIllustrationPhase(job.id, "checking")
            let inspection: StoryImageInspection
            do {
                inspection = try await GenerationRequestContext.$operationID.withValue(root + "-check-\(draw)") {
                    try await StoryAI.inspectImage(image, story: story, direction: direction, references: references)
                }
            } catch {
                guard current(job, attempt: attempt) != nil else { return }
                try store.saveImage(image, stage: stage, sessionID: story.id)
                return
            }
            guard current(job, attempt: attempt) != nil else { return }
            if inspection.accepts(direction) {
                try store.saveImage(image, stage: stage, sessionID: story.id, verifiedDirection: direction)
                return
            }
            if draw == 1 {
                // Quality advice is not a gate for playing the story. Keep the
                // picture visible, but do not promote it to a canonical sample.
                try store.saveImage(image, stage: stage, sessionID: story.id)
                return
            }
            rejected = image
            correction = String(decoding: try JSONEncoder().encode(inspection), as: UTF8.self)
        }
    }

    private func isLegacyRejectedImage(_ job: GenerationJob) -> Bool {
        job.kind == .image && job.errorMessage == StoryAIError.illustrationRejected.localizedDescription
    }

    /// Older builds hid completed pictures after two quality objections. Restore
    /// the last valid JPEG locally; missing cache never submits a paid request.
    private func restoreRejectedImage(_ job: GenerationJob, attempt: UUID) async {
        defer {
            if running[job.id] == attempt {
                running.removeValue(forKey: job.id)
                tasks.removeValue(forKey: job.id)
                if !store.jobs.contains(where: { $0.id == job.id && isLegacyRejectedImage($0) }) { resume() }
            }
        }
        guard let stage = job.imageStage, let id = job.snapshot?.id else { return }
        for draw in [1, 0] {
            let image = await StoryAI.cachedIllustration(operationID: job.id.uuidString + "-draw-\(draw)")
            guard !isSuspended, running[job.id] == attempt,
                  store.jobs.contains(where: { $0.id == job.id && isLegacyRejectedImage($0) }),
                  let story = store.stories.first(where: { $0.id == id }), job.matches(story) else { return }
            guard let image else { continue }
            do {
                try store.saveImage(image, stage: stage, sessionID: id)
                if store.removeJob(job.id) { job.operationIDs.forEach { StoryBackgroundTransport.shared.discard($0) } }
            } catch { store.setJobError(job.id, error.localizedDescription) }
            return
        }
    }
}

enum StoryPersistenceError: LocalizedError {
    case save
    case missingCastPhoto
    var errorDescription: String? {
        switch self {
        case .save: return "Не удалось сохранить сказку на iPhone. Освободите место и повторите — исходный ответ сохранён в задании."
        case .missingCastPhoto: return "Не удалось найти сохранённое фото участников. Добавьте фото снова и начните новую сказку. Ваше описание участников сохранено."
        }
    }
}
