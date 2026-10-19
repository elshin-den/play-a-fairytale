import Foundation

// The runner compiles the actual StoryModels and StoryGeneration sources with these
// platform/network boundary doubles. Persistence, matching and queue logic are real.
protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
struct UIImage {
    init?(contentsOfFile path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
    }
}
@propertyWrapper struct OfflineTaskLocal<Value: Sendable> {
    private let storage: TaskLocal<Value>
    init(wrappedValue: Value) { storage = TaskLocal(wrappedValue: wrappedValue) }
    var wrappedValue: Value { storage.get() }
    var projectedValue: TaskLocal<Value> { storage }
}
enum GenerationRequestContext {
    @OfflineTaskLocal static var operationID: String?
    @OfflineTaskLocal static var attemptStartedAt: Date? = nil
}
final class StoryBackgroundTransport {
    static let shared = StoryBackgroundTransport()
    var discardedIDs: Set<String> = []
    func discard(_ id: String) { discardedIDs.insert(id) }
}
enum StoryPhotoStorage {
    static var fixtures: [String: Data] = [:]
    static func data(filename: String?) -> Data? { filename.flatMap { fixtures[$0] } }
}
enum StoryResponsePolling {
    static var recoverableIDs: Set<String> = []
    static func canResume(_ id: String, includeCompleted: Bool = false) -> Bool { recoverableIDs.contains(id) }
}
enum OfflineBoundary: Error { case unexpectedGeneration }
enum StoryAIError: Error { case invalidResponse, illustrationRejected }
@MainActor
enum OfflineAPI {
    static var controlledPlans: Set<String> = []
    static var creationInputs: [String: [String]] = [:]
    static var creationPhotos: [String: [Data?]] = [:]
    static var pendingPlans: [String: CheckedContinuation<StoryPlan, Error>] = [:]
    static var controlledDiscoveries: Set<String> = []
    static var discoverySnapshots: [String: [StorySession]] = [:]
    static var imageSnapshots: [String: [StorySession]] = [:]
    static var controlledImages: Set<String> = []
    static var pendingImages: [String: CheckedContinuation<Data, Error>] = [:]
    static var pendingDiscoveries: [String: CheckedContinuation<DiscoveryBeat, Error>] = [:]
    static var inspectionRejections: [String: Int] = [:]
    static var inspectionCalls: [String: Int] = [:]
    static var referenceBytes: [String: [[Data]]] = [:]
    static var heldInspections: Set<String> = []
    static var pendingInspections: [String: CheckedContinuation<StoryImageInspection, Error>] = [:]
    static var preparedDirections: [String: Int] = [:]
    static var cachedImages: [String: Data] = [:]
    static var inspectionFailures: Set<String> = []
    static var correctionFailures: Set<String> = []

    static func createPlan(idea: String, castPhotoData: Data?) async throws -> StoryPlan {
        let id = GenerationRequestContext.operationID ?? "missing-operation-id"
        creationInputs[id, default: []].append(idea)
        creationPhotos[id, default: []].append(castPhotoData)
        guard controlledPlans.contains(id) else { throw OfflineBoundary.unexpectedGeneration }
        return try await withCheckedThrowingContinuation { pendingPlans[id] = $0 }
    }

    static func finishPlan(_ job: GenerationJob, with plan: StoryPlan) throws {
        guard let continuation = pendingPlans.removeValue(forKey: job.id.uuidString) else {
            throw CheckFailure(description: "Controlled story creation did not start: \(job.id)")
        }
        continuation.resume(returning: plan)
    }

    static func discovery(for story: StorySession) async throws -> DiscoveryBeat {
        let id = GenerationRequestContext.operationID ?? "missing-operation-id"
        discoverySnapshots[id, default: []].append(story)
        guard controlledDiscoveries.contains(id) else { throw OfflineBoundary.unexpectedGeneration }
        return try await withCheckedThrowingContinuation { pendingDiscoveries[id] = $0 }
    }

    static func finishImage(_ job: GenerationJob, with result: Result<Data, Error>) throws {
        guard let continuation = pendingImages.removeValue(forKey: job.id.uuidString) else {
            throw CheckFailure(description: "Controlled image did not start: \(job.id)")
        }
        continuation.resume(with: result)
    }

    static func finish(_ job: GenerationJob, with beat: DiscoveryBeat) throws {
        guard let continuation = pendingDiscoveries.removeValue(forKey: job.id.uuidString) else {
            throw CheckFailure(description: "Controlled discovery did not start: \(job.id)")
        }
        continuation.resume(returning: beat)
    }
}
@MainActor
enum StoryAI {
    static func cachedIllustration(operationID: String) async -> Data? { OfflineAPI.cachedImages[operationID] }
    static func cancelRemoteResponse(id: String) async {}
    static func finishRemoteResponse(id: String) async {}
    static func cleanupRemoteResponses() async {}
    static func createPlan(previousStories: [StorySession], idea: String, mascotStory: Bool, castPhotoData: Data? = nil) async throws -> StoryPlan {
        try await OfflineAPI.createPlan(idea: idea, castPhotoData: castPhotoData)
    }
    static func afterDiscovery(for story: StorySession, photoData: Data? = nil) async throws -> DiscoveryBeat {
        try await OfflineAPI.discovery(for: story)
    }
    static func afterBuilding(for story: StorySession, photoData: Data? = nil) async throws -> BuildBeat {
        throw OfflineBoundary.unexpectedGeneration
    }
    static func middle(for story: StorySession) async throws -> String { throw OfflineBoundary.unexpectedGeneration }
    static func endingBeat(for story: StorySession) async throws -> EndingBeat { throw OfflineBoundary.unexpectedGeneration }
    static func prepareArtDirection(for story: StorySession, stage: ImageStage) async throws -> StoryArtDirection {
        let id = GenerationRequestContext.operationID ?? "missing-id"
        OfflineAPI.preparedDirections[id, default: 0] += 1
        let existing = story.characterPassports ?? []
        let added = (story.plan.castRoster ?? []).filter { member in !existing.contains { $0.id == member.id } }.map {
            StoryCharacterPassport(id: $0.id, name: $0.name, aliases: $0.aliases, appearance: $0.visualDescription, clothing: "Fixed green clothes", distinctiveDetails: "No additional accessories")
        }
        let fallback = StoryCharacterPassport(id: "fixture-hero", name: "Fixture hero", aliases: [], appearance: "A cartoon creature", clothing: "No clothing", distinctiveDetails: "Two horns")
        let all = existing + added
        return StoryArtDirection(newCharacters: all.isEmpty ? [fallback] : added, visibleCharacterIDs: all.isEmpty ? [fallback.id] : all.map(\.id), outfitChanges: [])
    }
    static func inspectImage(_ image: Data, story: StorySession, direction: StoryArtDirection, references: [StoryImageReference]) async throws -> StoryImageInspection {
        let id = (GenerationRequestContext.operationID ?? "missing-id").components(separatedBy: "-check-")[0]
        OfflineAPI.inspectionCalls[id, default: 0] += 1
        if OfflineAPI.inspectionFailures.contains(id) { throw OfflineBoundary.unexpectedGeneration }
        if OfflineAPI.heldInspections.contains(id) {
            return try await withCheckedThrowingContinuation { OfflineAPI.pendingInspections[id] = $0 }
        }
        let rejects = OfflineAPI.inspectionRejections[id, default: 0] > 0
        if rejects { OfflineAPI.inspectionRejections[id, default: 0] -= 1 }
        return StoryImageInspection(passed: !rejects, characters: direction.visibleCharacterIDs.map { .init(id: $0, count: rejects ? 2 : 1, matchesAppearance: true, matchesClothing: true) }, unexpectedCharacters: false, issues: rejects ? ["Remove the duplicate character"] : [])
    }
    static func image(for story: StorySession, stage: ImageStage, direction: StoryArtDirection? = nil, references: [StoryImageReference] = [], correction: String? = nil, rejectedImage: Data? = nil) async throws -> Data {
        let raw = GenerationRequestContext.operationID ?? "missing-operation-id"
        let id = raw.components(separatedBy: "-draw-")[0]
        OfflineAPI.imageSnapshots[id, default: []].append(story)
        OfflineAPI.referenceBytes[id, default: []].append(references.map(\.bytes))
        if raw.hasSuffix("-draw-1") && OfflineAPI.correctionFailures.contains(id) { throw OfflineBoundary.unexpectedGeneration }
        if OfflineAPI.controlledImages.contains(id) {
            return try await withCheckedThrowingContinuation { OfflineAPI.pendingImages[id] = $0 }
        }
        return Data([0x01, 0x23, 0x45])
    }
}

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
@MainActor
struct StoryLifecycleChecks {
    private static var assertionCount = 0

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        assertionCount += 1
        guard try condition() else { throw CheckFailure(description: message) }
    }

    private static func temporaryRoot(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoryLifecycleChecks-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func plan() throws -> StoryPlan {
        let data = Data(#"""
        {
          "title": "Гусеница и ворота великана",
          "introduction": "Кот и Эльза встретили гусеницу у ворот.",
          "parentHint": "Взрослый играет великана.",
          "openingScene": "The chosen cast at a fairy-tale gate.",
          "dynamicActivities": true,
          "visualCharacter": "Super Cat, Elsa and a living caterpillar.",
          "storyGoal": "Вернуть гусенице дорогу домой.",
          "gentleObstacle": "Великан закрыл ворота.",
          "returningDetail": "Великан чихает от щекотки.",
          "storyBible": "Кот и Эльза помогают живой гусенице; великан боится щекотки.",
          "userFacts": ["Кот и Эльза участвуют вместе", "Гусеница живая"],
          "routeA": {"label": "Поговорить", "findNarration": "Кот окликнул великана.", "findTask": "Придумайте приветствие.", "searchScene": "The cat talks to the giant."},
          "routeB": {"label": "Пойти по следам", "findNarration": "Эльза заметила следы.", "findTask": "Покажите путь на полу.", "searchScene": "Elsa follows the tracks."}
        }
        """#.utf8)
        return try JSONDecoder().decode(StoryPlan.self, from: data)
    }

    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private static func legacyDecoding() throws {
        // This fixture deliberately omits every field introduced for voice, photos,
        // plot memory and durable jobs. It is not made by the new encoder.
        let legacy = Data(#"""
        [{
          "id":"DD4594E3-CB80-4DBA-B5AC-7C1F3F349970",
          "startedAt":100,
          "plan": {
            "title":"Старая сказка", "introduction":"Жил-был кот.",
            "parentHint":"Играйте вместе.", "openingScene":"A cat.",
            "findTask":"Найдите помощника.", "buildTask":"Помогите коту.",
            "playTask":"Скажите коту доброе слово."
          },
          "step":4, "foundItems":"Живая гусеница", "construction":"Мостик",
          "childLine":"Иди сюда", "endingIdea":"Друзья встретились",
          "middleNarration":"Кот пришёл.", "endingNarration":"",
          "imageFiles":{"opening":"saved-opening.jpg"}
        }]
        """#.utf8)
        let root = try temporaryRoot("legacy")
        defer { try? FileManager.default.removeItem(at: root) }
        try legacy.write(to: root.appendingPathComponent("stories.json"))
        try Data(#"{"castDraft":"Старые участники","draftID":"01BFCDE1-784E-4FB0-809E-AAB810232BB5","jobs":[]}"#.utf8).write(to: root.appendingPathComponent("state.json"))
        let oldJob = try JSONDecoder().decode(GenerationJob.self, from: Data(#"{"id":"01BFCDE1-784E-4FB0-809E-AAB810232BB5","kind":"newStory","idea":"Кот","createdAt":100}"#.utf8))
        try check(oldJob.castPhotoFilename == nil, "Legacy generation without a family photo must decode")
        let store = StoryStore(rootURL: root)
        try check(store.stories.count == 1, "A legacy library must remain readable")
        let story = store.stories[0]
        try check(story.title == "Старая сказка" && story.step == .build, "Legacy title and progress must survive")
        try check(story.initialIdea == nil && story.castPhotoFilename == nil && story.foundPhotoFilename == nil && story.constructionPhotoFilename == nil, "Missing optional voice/photo fields must decode as nil")
        try check(story.plan.storyBible == nil && story.plan.userFacts == nil && story.endingFacts == nil, "Missing fact ledgers must decode as nil")
        try check(story.maxVisitedStep == nil && story.plan.castRoster == nil, "Legacy stories without a navigation high-water mark or cast roster must remain readable")
        try check(story.findTaskText == "Найдите помощника." && story.buildTaskText == "Помогите коту.", "Legacy task fallback must remain available")
        try check(story.imageFiles["opening"] == "saved-opening.jpg", "Legacy saved illustration references must survive")
        try check(store.jobs.isEmpty && store.castPhotoDraftFilename == nil && store.castDraft == "Старые участники", "Legacy draft state must load without a fabricated cast photo")
    }

    private static func persistenceRoundTrip() throws {
        let root = try temporaryRoot("roundtrip")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let storyID = UUID()
        let cast = "С нами Супер Кот, Эльза и гусеница.\nКот боится воды, а Эльза умеет петь."
        store.castDraft = cast
        try check(store.start(try plan(), mascotStory: false, initialIdea: cast, id: storyID), "Story must save before becoming active")
        let found = "Начало записи: нашли настоящую гусеницу.\nСередина: она зелёная и прячется под листом.\nКонец: мы придумали назвать её Луна."
        let built = "Сначала позвали Эльзу. Потом спели тихую песню. Кот показал обходной путь."
        let final = "Великан открыл ворота. Луна пошла сама. Кот и Эльза остались друзьями."
        try check(store.updateStory(storyID) {
            $0.step = .act
            $0.foundItems = found
            $0.construction = built
            $0.finalResponse = final
            $0.childLine = "Луна, мы рядом"
            $0.endingIdea = "Друзья возвращаются домой"
            $0.foundPhotoFilename = "95D54D78-7694-4995-B8FB-2E7B54F73EA3.jpg"
            $0.constructionPhotoFilename = "CDEB5B77-F4B4-4FDC-8FD2-6FDFF82CDE99.jpg"
            $0.routeIndex = 1
            $0.endingChoiceIndex = 0
            $0.discoveryBeat = DiscoveryBeat(foundNarration: "Луна выглянула.", buildNarration: "Великан слушал.", buildTask: "Спойте ответ.", constructionPurpose: "Помочь ему услышать.", foundScene: "A living caterpillar.", buildScene: "The cast sings.", userFacts: [found])
            $0.buildBeat = BuildBeat(middleNarration: "Великан отпер дверь.", playNarration: "Кот позвал друзей.", playTask: "Решите, кто пойдёт первым.", middleScene: "An open gate.", playScene: "Friends at the gate.", choiceA: "Пропустить Луну", choiceB: "Пойти вместе", userFacts: [found, built])
            $0.middleNarration = "Великан отпер дверь."
            $0.endingNarration = "Все вернулись домой."
            $0.finalSceneOverride = "The whole cast returns."
            $0.endingFacts = [found, built, final]
        }, "Voice, photo references and scene facts must persist together")
        try store.saveImage(Data([0x01, 0x23, 0x45]), stage: .opening, sessionID: storyID)
        let snapshot = try require(store.active, "Missing active story")
        let job = GenerationJob(kind: .ending, snapshot: snapshot, idea: cast, previousStories: [snapshot])
        try check(store.enqueue(job), "Pending generation must be durable")
        let savedStory = try encoded(snapshot)
        let savedJob = try encoded(job)
        let reopened = StoryStore(rootURL: root)
        try check(reopened.activeID == storyID, "Active story must reopen after app termination")
        try check(reopened.castDraft == cast && reopened.draftID == store.draftID, "Complete spoken cast draft and draft identity must reopen")
        try check(reopened.stories.count == 1 && reopened.jobs.count == 1, "Story and pending job must reopen once")
        let reopenedStory = try require(reopened.active, "Missing reopened story")
        try check(try encoded(reopenedStory) == savedStory, "Every story field, full transcript and photo reference must round-trip without loss")
        try check(try encoded(reopened.jobs[0]) == savedJob, "Pending job must retain the exact input snapshot across restart")
        try check(reopenedStory.foundItems.contains("Начало записи") && reopenedStory.foundItems.contains("Середина") && reopenedStory.foundItems.contains("Конец"), "Beginning, middle and end of voice transcript must all survive")
        try check(reopenedStory.initialIdea == cast && reopenedStory.finalResponse == final, "Original cast and complete final reply must survive")
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw CheckFailure(description: message) }
        return value
    }

    private static func discoveryBeat(_ marker: String) -> DiscoveryBeat {
        DiscoveryBeat(foundNarration: "Встреча \(marker)", buildNarration: "Испытание \(marker)", buildTask: "Задание \(marker)", constructionPurpose: "Цель \(marker)", foundScene: "Discovery \(marker)", buildScene: "Action \(marker)", userFacts: ["Факт \(marker)"])
    }

    private static func buildBeat(_ marker: String) -> BuildBeat {
        BuildBeat(middleNarration: "Событие \(marker)", playNarration: "Решение \(marker)", playTask: "Игра \(marker)", middleScene: "Middle \(marker)", playScene: "Play \(marker)", choiceA: "Первый \(marker)", choiceB: "Второй \(marker)", userFacts: ["Факт \(marker)"])
    }

    private static func matchingDependencies() throws {
        var base = StorySession(plan: try plan(), mascotStory: false, initialIdea: "Кот и Эльза")
        base.routeIndex = 0
        base.foundItems = "Живая гусеница"
        base.foundPhotoFilename = "found.jpg"
        base.construction = "Спели песню"
        base.constructionPhotoFilename = "action.jpg"
        base.finalResponse = "Ворота открылись"
        base.endingChoiceIndex = 0
        base.childLine = "Привет"
        base.endingIdea = "Идём домой"
        let images: [(String, GenerationJob, Int)] = [
            ("opening", GenerationJob(kind: .image, snapshot: base, imageStage: .opening), 0),
            ("search", GenerationJob(kind: .image, snapshot: base, imageStage: .search), 1),
            ("found", GenerationJob(kind: .image, snapshot: base, imageStage: .found), 2),
            ("build image", GenerationJob(kind: .image, snapshot: base, imageStage: .build), 2),
            ("middle image", GenerationJob(kind: .image, snapshot: base, imageStage: .middle), 3),
            ("play", GenerationJob(kind: .image, snapshot: base, imageStage: .play), 3),
            ("ending image", GenerationJob(kind: .image, snapshot: base, imageStage: .ending), 4)
        ]
        let textJobs: [(String, GenerationJob, Int)] = [
            ("discovery", GenerationJob(kind: .discovery, snapshot: base), 2),
            ("build", GenerationJob(kind: .build, snapshot: base), 3),
            ("legacy middle", GenerationJob(kind: .middle, snapshot: base), 3),
            ("ending", GenerationJob(kind: .ending, snapshot: base), 4)
        ]
        let changes: [(String, Int, (inout StorySession) -> Void)] = [
            ("route", 1, { $0.routeIndex = 1 }),
            ("first complete transcript", 2, { $0.foundItems += " и бабочка" }),
            ("first photo", 2, { $0.foundPhotoFilename = "new-found.jpg" }),
            ("second complete transcript", 3, { $0.construction += " и потанцевали" }),
            ("second photo", 3, { $0.constructionPhotoFilename = "new-action.jpg" }),
            ("ending route", 4, { $0.endingChoiceIndex = 1 }),
            ("final response", 4, { $0.finalResponse = "Великан пошёл с нами" }),
            ("legacy child line", 4, { $0.childLine = "Пойдём вместе" }),
            ("legacy ending idea", 4, { $0.endingIdea = "Все остались в замке" })
        ]
        for (label, job, dependencyDepth) in images + textJobs {
            try check(job.matches(base), "Unchanged snapshot should match \(label)")
            let otherStory = StorySession(plan: try plan(), mascotStory: false)
            try check(!job.matches(otherStory), "A result must never attach to a different story: \(label)")
            var navigated = base
            navigated.step = .ending
            try check(job.matches(navigated), "Navigation alone must not invalidate \(label)")
            for (changeLabel, firstAffectedDepth, mutate) in changes {
                var changed = base
                mutate(&changed)
                let shouldMatch = dependencyDepth < firstAffectedDepth
                try check(job.matches(changed) == shouldMatch, "Wrong stale-result decision: \(label), changed \(changeLabel)")
            }
        }
        try check(!GenerationJob(kind: .newStory).matches(base), "A creation job without snapshot must not match an existing story")

        var previouslyGenerated = base
        previouslyGenerated.discoveryBeat = discoveryBeat("old")
        previouslyGenerated.buildBeat = buildBeat("old")
        previouslyGenerated.middleNarration = "Прежнее продолжение"
        previouslyGenerated.finalSceneOverride = "Old ending scene"
        previouslyGenerated.endingNarration = "Прежний финал"
        var regeneratedDiscovery = previouslyGenerated
        regeneratedDiscovery.discoveryBeat = discoveryBeat("new")
        for kind in [GenerationJob.Kind.build, .middle, .ending] {
            try check(!GenerationJob(kind: kind, snapshot: previouslyGenerated).matches(regeneratedDiscovery), "A downstream \(kind) job must reject a changed discovery beat even when raw answers are identical")
        }
        try check(GenerationJob(kind: .discovery, snapshot: previouslyGenerated).matches(regeneratedDiscovery), "The discovery job must ignore its own output for idempotent commit")
        for stage in [ImageStage.found, .build] {
            try check(!GenerationJob(kind: .image, snapshot: previouslyGenerated, imageStage: stage).matches(regeneratedDiscovery), "Illustration \(stage) must reject a regenerated scene")
        }
        var regeneratedBuild = previouslyGenerated
        regeneratedBuild.buildBeat = buildBeat("new")
        for stage in [ImageStage.middle, .play] {
            try check(!GenerationJob(kind: .image, snapshot: previouslyGenerated, imageStage: stage).matches(regeneratedBuild), "Illustration \(stage) must reject a changed build scene")
        }
        try check(!GenerationJob(kind: .ending, snapshot: previouslyGenerated).matches(regeneratedBuild), "A final scene must use the latest build beat")
        try check(GenerationJob(kind: .build, snapshot: previouslyGenerated).matches(regeneratedBuild), "The build job must ignore its own output for idempotent commit")
        var regeneratedEnding = previouslyGenerated
        regeneratedEnding.finalSceneOverride = "New ending scene"
        try check(!GenerationJob(kind: .image, snapshot: previouslyGenerated, imageStage: .ending).matches(regeneratedEnding), "Final illustration must reject a regenerated final scene")
        try check(GenerationJob(kind: .image, snapshot: previouslyGenerated, imageStage: .opening).matches(regeneratedEnding), "Later changes must not invalidate the opening illustration")
    }

    private static func queueDedupeAndNavigation() async throws {
        let root = try temporaryRoot("queue")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let firstID = UUID()
        let otherID = UUID()
        let sharedPlan = try plan()
        try check(store.start(sharedPlan, mascotStory: false, id: firstID), "First story should save")
        try check(store.start(sharedPlan, mascotStory: false, id: otherID), "Second story should save")
        try check(store.start(sharedPlan, mascotStory: false, id: firstID), "Re-applying an already saved creation must succeed")
        try check(store.stories.count == 2 && store.activeID == otherID, "Idempotent creation must not duplicate a story or steal navigation")
        store.goHome()
        try check(store.start(sharedPlan, mascotStory: false, id: firstID) && store.activeID == nil, "A recovered creation must not reopen a story after the user went home")

        let story = try require(store.stories.first { $0.id == firstID }, "Missing first story")
        let generation = StoryGeneration(store: store)
        // These synchronous MainActor calls inspect the real enqueue/dedupe path
        // before its async runner is scheduled. All API doubles fail offline.
        generation.enqueue(.discovery, story: story)
        generation.enqueue(.discovery, story: story)
        try check(store.jobs.count == 1, "Repeated continue taps must enqueue discovery only once")
        let firstJob = store.jobs[0]
        try check(store.enqueue(firstJob) && store.jobs.count == 1, "Re-enqueueing the same operation ID must be idempotent")
        var corrected = story
        corrected.foundItems = "Исправили голосовой ответ"
        generation.enqueue(.discovery, story: corrected)
        try check(store.jobs.count == 2, "A corrected answer must be eligible for a fresh job")
        generation.enqueue(.build, story: corrected)
        try check(store.jobs.count == 3, "Different generation stages must not suppress each other")
        generation.image(.opening, story: story)
        generation.image(.opening, story: story)
        try check(store.jobs.count == 4, "The same pending illustration must enqueue once")
        generation.image(.search, story: story)
        generation.image(.search, story: story)
        try check(store.jobs.count == 5, "Illustration dedupe must be per stage")
        generation.start(idea: "Кот и Эльза")
        generation.start(idea: "Кот и Эльза")
        try check(store.jobs.filter { $0.kind == .newStory }.count == 1, "Repeated new-story taps must enqueue once")
        let reopened = StoryStore(rootURL: root)
        try check(reopened.jobs.count == store.jobs.count, "The deduplicated queue must survive restart")
        for job in store.jobs { generation.cancel(job) }
        for _ in 0..<20 { await Task.yield() }
    }

    private static func eventually(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw CheckFailure(description: "Timed out: \(message)")
    }

    private static func backgroundCommitTargetsSnapshot() async throws {
        let root = try temporaryRoot("exact-story")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let targetID = UUID(), otherID = UUID()
        let sharedPlan = try plan()
        try check(store.start(sharedPlan, mascotStory: false, id: targetID), "Target story should save")
        try check(store.updateStory(targetID) { $0.step = .find; $0.foundItems = "Полный ответ целевой истории" }, "Target input should save")
        let snapshot = try require(store.active, "Missing target snapshot")
        try check(store.start(sharedPlan, mascotStory: false, id: otherID), "Other story should save")
        let generation = StoryGeneration(store: store)
        let job = GenerationJob(kind: .discovery, snapshot: snapshot)
        OfflineAPI.controlledDiscoveries.insert(job.id.uuidString)
        try check(store.enqueue(job), "Controlled pending job should save")
        generation.resume()
        try await eventually("discovery starts") { OfflineAPI.pendingDiscoveries[job.id.uuidString] != nil }
        try check(store.activeID == otherID, "The user may browse another story during generation")
        try OfflineAPI.finish(job, with: discoveryBeat("target-result"))
        try await eventually("result and illustration commit") { store.jobs.isEmpty }
        let target = try require(store.stories.first { $0.id == targetID }, "Missing completed target")
        let other = try require(store.stories.first { $0.id == otherID }, "Missing other story")
        try check(target.discoveryBeat?.foundNarration == "Встреча target-result", "The result must commit to its original story ID")
        try check(other.discoveryBeat == nil && other.imageFiles.isEmpty, "The active unrelated story must not receive the result or illustration")
        try check(store.activeID == otherID, "An asynchronous completion must not steal navigation")
        try check(target.step == .found && target.imageFiles[ImageStage.found.rawValue] != nil, "The completed target must advance and retain its own illustration")
        try check(OfflineAPI.discoverySnapshots[job.id.uuidString]?.count == 1, "An ordinary pending operation should execute once")
        let reopened = StoryStore(rootURL: root)
        try check(reopened.stories.first { $0.id == targetID }?.discoveryBeat?.foundNarration == "Встреча target-result", "Asynchronously committed results must survive another restart")
    }

    private static func staleCompletionIsDiscarded() async throws {
        let root = try temporaryRoot("stale")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let id = UUID()
        try check(store.start(try plan(), mascotStory: false, id: id), "Stale-result fixture should save")
        try check(store.updateStory(id) { $0.step = .find; $0.foundItems = "Старая неполная запись" }, "Old input should save")
        let snapshot = try require(store.active, "Missing stale snapshot")
        let job = GenerationJob(kind: .discovery, snapshot: snapshot)
        OfflineAPI.controlledDiscoveries.insert(job.id.uuidString)
        try check(store.enqueue(job), "Stale-result operation should save")
        let generation = StoryGeneration(store: store)
        generation.resume()
        try await eventually("old request starts") { OfflineAPI.pendingDiscoveries[job.id.uuidString] != nil }
        try check(store.updateStory(id) {
            $0.foundItems = "Перезаписали полный ответ, включая гусеницу и Эльзу"
            $0.foundPhotoFilename = "replacement.jpg"
        }, "The replacement answer should save while old generation is running")
        try OfflineAPI.finish(job, with: discoveryBeat("obsolete"))
        try await eventually("stale job is removed") { store.jobs.isEmpty }
        let current = try require(store.active, "Missing corrected story")
        try check(current.discoveryBeat == nil && current.imageFiles.isEmpty, "A stale completion must not overwrite corrected input or start an illustration")
        try check(current.foundItems.contains("Перезаписали") && current.foundPhotoFilename == "replacement.jpg", "The entire corrected answer and photo must remain intact")
        try check(current.step == .find, "Discarding a stale result must not advance the stage")
    }

    private static func recoveredPendingJobResumesOnce() async throws {
        let root = try temporaryRoot("recovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let beforeTermination = StoryStore(rootURL: root)
        let id = UUID()
        try check(beforeTermination.start(try plan(), mascotStory: false, initialIdea: "Кот и Эльза", id: id), "Recovery story should save")
        try check(beforeTermination.updateStory(id) { $0.step = .find; $0.foundItems = "Первая, средняя и последняя детали ответа" }, "Recovery input should save")
        let snapshot = try require(beforeTermination.active, "Missing recovery snapshot")
        let job = GenerationJob(kind: .discovery, snapshot: snapshot)
        try check(beforeTermination.enqueue(job), "Pending job must reach disk before simulated termination")
        let reopened = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: reopened)
        OfflineAPI.controlledDiscoveries.insert(job.id.uuidString)
        generation.resume()
        generation.resume()
        try await eventually("recovered request starts") { OfflineAPI.pendingDiscoveries[job.id.uuidString] != nil }
        try check(OfflineAPI.discoverySnapshots[job.id.uuidString]?.count == 1, "Repeated resume events must execute one recovered pending request")
        try check(OfflineAPI.discoverySnapshots[job.id.uuidString]?.first?.foundItems == snapshot.foundItems, "Recovery must send the complete original snapshot")
        try OfflineAPI.finish(job, with: discoveryBeat("recovered"))
        try await eventually("recovered request and image finish") { reopened.jobs.isEmpty }
        generation.resume()
        for _ in 0..<10 { await Task.yield() }
        try check(OfflineAPI.discoverySnapshots[job.id.uuidString]?.count == 1, "A completed recovered operation must not run again")
        let savedAgain = StoryStore(rootURL: root)
        try check(savedAgain.jobs.isEmpty && savedAgain.stories.count == 1, "Successful recovery must persist queue cleanup without duplicating the story")
        try check(savedAgain.active?.discoveryBeat?.foundNarration == "Встреча recovered", "Recovery must persist the generated continuation")
    }

    private static func failedCreationCanStartAgainWithReviewedDraft() async throws {
        let root = try temporaryRoot("creation-retry")
        defer { try? FileManager.default.removeItem(at: root) }
        let originalStore = StoryStore(rootURL: root)
        let firstGeneration = StoryGeneration(store: originalStore)
        try check(firstGeneration.start(idea: "Неполное старое пожелание") == .started, "First creation must report that it started")
        let failedJob = try require(originalStore.jobs.first, "Missing first creation job")
        // The uncontrolled API double fails, reproducing the durable .newStory error.
        try await eventually("first creation fails") { originalStore.jobs.first?.errorMessage != nil }
        try check(firstGeneration.busyMessage == nil && originalStore.jobs.count == 1, "Failed creation leaves an error job while the start button is available again")
        let reviewedDraft = "Теперь участвуют Эльза, Супер Кот и живая гусеница Луна. Гусеницу не переносим."
        originalStore.castDraft = reviewedDraft
        let reopened = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: reopened)
        try check(reopened.jobs.first?.id == failedJob.id, "The failed creation must survive restart for this regression")
        try check(generation.start(idea: reopened.castDraft) == .started, "A persisted failed creation must not silently block the new-story button")
        let replacement = try require(reopened.jobs.first { $0.kind == .newStory && $0.errorMessage == nil }, "Missing fresh creation attempt")
        OfflineAPI.controlledPlans.insert(replacement.id.uuidString)
        try check(replacement.id != failedJob.id && replacement.idea == reviewedDraft, "Retry from the main button must use a fresh request and complete current reviewed draft")
        try check(!reopened.jobs.contains { $0.id == failedJob.id }, "A durable fresh attempt should replace the failed creation")
        try check(generation.start(idea: reviewedDraft) == .alreadyRunning, "A repeated start must report that creation is already running")
        try check(generation.retry(failedJob) == .alreadyRunning, "A stale retry action must not start a second creation")
        try await eventually("replacement creation reaches API") { OfflineAPI.pendingPlans[replacement.id.uuidString] != nil }
        try check(OfflineAPI.creationInputs[replacement.id.uuidString] == [reviewedDraft], "The full reviewed cast request must reach the API boundary exactly once")
        try OfflineAPI.finishPlan(replacement, with: plan())
        try await eventually("replacement story and opening image finish") { reopened.jobs.isEmpty }
        try check(reopened.stories.count == 1 && reopened.active?.id == replacement.id, "The fresh attempt must create one visible story")
        try check(reopened.active?.initialIdea == reviewedDraft && reopened.castDraft == reviewedDraft, "Creating a story must retain the entire reviewed cast request")
    }

    private static func restoredCreationIsExplicitlyResumed() async throws {
        let root = try temporaryRoot("creation-resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let existing = GenerationJob(kind: .newStory, idea: "Кот, Эльза и Луна")
        try check(store.enqueue(existing), "The restored creation fixture must reach disk")
        let reopened = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: reopened)
        OfflineAPI.controlledPlans.insert(existing.id.uuidString)
        try check(generation.start(idea: "Другое пожелание") == .alreadyRunning, "A restored unfinished creation must give an explicit result without duplicating it")
        try await eventually("restored creation resumes on button press") { OfflineAPI.pendingPlans[existing.id.uuidString] != nil }
        try check(OfflineAPI.creationInputs[existing.id.uuidString] == [existing.idea!], "Pressing start must resume the original durable request exactly once")
        try OfflineAPI.finishPlan(existing, with: plan())
        try await eventually("restored creation completes") { reopened.jobs.isEmpty }
        try check(reopened.stories.count == 1, "Resuming an existing creation must not create a duplicate story")
    }

    private static func cancelledCreationCannotReplaceNextAttempt() async throws {
        let root = try temporaryRoot("cancelled-creation")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        let idea = "Эльза и живая гусеница возвращают дракончику голос."
        store.castDraft = idea
        try check(generation.start(idea: idea) == .started, "Creation should start before cancellation")
        let cancelled = try require(store.jobs.first, "Missing cancellable job")
        OfflineAPI.controlledPlans.insert(cancelled.id.uuidString)
        try await eventually("cancellable request starts") { OfflineAPI.pendingPlans[cancelled.id.uuidString] != nil }
        generation.cancel(cancelled)
        try check(store.jobs.isEmpty && generation.busyJob == nil, "Cancel must remove the spinner and durable job")
        try check(StoryBackgroundTransport.shared.discardedIDs.contains(cancelled.id.uuidString), "Cancel must retire the corresponding network transfer")
        let reopened = StoryStore(rootURL: root)
        try check(reopened.jobs.isEmpty && reopened.castDraft == idea, "Cancelled generation must not resume and must preserve the full draft")
        try check(generation.start(idea: idea) == .started, "User can explicitly start again after cancellation")
        let replacement = try require(store.jobs.first, "Missing replacement job")
        OfflineAPI.controlledPlans.insert(replacement.id.uuidString)
        try check(replacement.id != cancelled.id, "Explicit retry must use a fresh operation identity")
        try await eventually("replacement request starts") { OfflineAPI.pendingPlans[replacement.id.uuidString] != nil }
        try OfflineAPI.finishPlan(cancelled, with: plan())
        for _ in 0..<20 { await Task.yield() }
        try check(store.stories.isEmpty && generation.busyJob?.id == replacement.id, "Late cancelled result must not create a story or stop the replacement spinner")
        try check(!OfflineAPI.imageSnapshots.values.flatMap({ $0 }).contains { $0.id == cancelled.id }, "Late cancelled creation must not start a paid illustration")
        try OfflineAPI.finishPlan(replacement, with: plan())
        try await eventually("replacement finishes") { store.jobs.isEmpty }
        try check(store.stories.count == 1 && store.active?.id == replacement.id, "Only the explicitly restarted creation may appear")
        try check(store.castDraft == idea, "The full voice draft must remain available after retry")
    }

    private static func castPhotoSurvivesRestartRetryAndReplay() async throws {
        let root = try temporaryRoot("cast-photo")
        defer { try? FileManager.default.removeItem(at: root) }
        let originalPhoto = "family-original.jpg"
        let newPhoto = "family-new.jpg"
        let bytes = Data([0xff, 0xd8, 0x13, 0x37])
        StoryPhotoStorage.fixtures[originalPhoto] = bytes
        StoryPhotoStorage.fixtures[newPhoto] = Data([0xff, 0xd8, 0x42])
        defer {
            StoryPhotoStorage.fixtures.removeValue(forKey: originalPhoto)
            StoryPhotoStorage.fixtures.removeValue(forKey: newPhoto)
        }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        try check(generation.start(idea: "  ") != .started, "An empty request without a photo must still be rejected")
        try check(store.setCastPhotoDraft(originalPhoto), "Cast photo draft must persist before creation")
        try check(generation.start(idea: "  ", castPhotoFilename: store.castPhotoDraftFilename) == .started, "A family photo alone must be sufficient to begin")
        let failed = try require(store.jobs.first, "Missing captured cast photo job")
        try check(failed.castPhotoFilename == originalPhoto && failed.idea?.contains("Участники на фото") == true, "Photo-only start must capture photo and a neutral idea")
        try await eventually("photo creation fails at controlled boundary") { store.jobs.first?.errorMessage != nil }
        try check(OfflineAPI.creationPhotos[failed.id.uuidString] == [bytes], "Captured photo bytes must reach the plan API once")
        try check(store.setCastPhotoDraft(newPhoto), "Replacing the next draft photo should save")
        let reopened = StoryStore(rootURL: root)
        try check(reopened.castPhotoDraftFilename == newPhoto && reopened.jobs.first?.castPhotoFilename == originalPhoto, "Restart must preserve distinct new draft and old queued photo")
        let resumed = StoryGeneration(store: reopened)
        try check(resumed.retry(try require(reopened.jobs.first, "Missing reopened photo job")) == .started, "Explicit retry of the captured photo should start")
        let retry = try require(reopened.jobs.first, "Missing fresh photo retry")
        OfflineAPI.controlledPlans.insert(retry.id.uuidString)
        try check(retry.id != failed.id && retry.castPhotoFilename == originalPhoto, "Retry must retain original photo even after draft replacement")
        try await eventually("photo retry reaches API") { OfflineAPI.pendingPlans[retry.id.uuidString] != nil }
        try check(OfflineAPI.creationPhotos[retry.id.uuidString] == [bytes], "Retry must use original bytes, not newer draft photo")
        try check(reopened.setCastPhotoDraft(nil), "Removing the draft photo while generating should save")
        try OfflineAPI.finishPlan(retry, with: plan())
        try await eventually("photo story finishes") { reopened.jobs.isEmpty }
        let story = try require(reopened.active, "Missing photo story")
        try check(story.castPhotoFilename == originalPhoto, "Created story must retain captured photo after draft removal")
        try check(OfflineAPI.imageSnapshots.values.flatMap({ $0 }).contains { $0.id == story.id && $0.castPhotoFilename == originalPhoto }, "Opening illustration must receive the captured family photo")
        let savedAgain = StoryStore(rootURL: root)
        try check(savedAgain.active?.castPhotoFilename == originalPhoto && savedAgain.castPhotoDraftFilename == nil, "Story photo must survive restart independently from draft")
        savedAgain.replay(story)
        let replay = try require(savedAgain.active, "Missing replay")
        try check(replay.id != story.id && replay.castPhotoFilename == originalPhoto && replay.initialIdea == story.initialIdea, "Replay must keep the same family reference with a fresh story identity")
        var replaced = story
        replaced.castPhotoFilename = newPhoto
        for stage in [ImageStage.opening, .search, .found, .build, .middle, .play, .ending] {
            let image = GenerationJob(kind: .image, snapshot: story, imageStage: stage)
            try check(image.matches(story) && !image.matches(replaced), "Image stage \(stage) must reject a changed cast photo")
        }
        try check(StoryPhotoStorage.fixtures[originalPhoto] == bytes, "Removing a draft photo must not remove a photo still used by saved stories")
    }

    private static func missingCastPhotoFailsBeforeAPI() async throws {
        let root = try temporaryRoot("missing-cast-photo")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        let filename = "missing-family.jpg"
        try check(store.setCastPhotoDraft(filename), "Missing-photo fixture should retain its reference")
        try check(generation.start(idea: "Мама и ребёнок", castPhotoFilename: filename) == .started, "Photo job must capture the requested reference durably")
        let job = try require(store.jobs.first, "Missing photo error job")
        try await eventually("missing photo fails locally") { store.jobs.first?.errorMessage != nil }
        try check(store.jobs.first?.errorMessage?.contains("фото участников") == true, "Unavailable photo must produce an explicit local error")
        try check(OfflineAPI.creationInputs[job.id.uuidString] == nil && store.stories.isEmpty, "Missing photo must fail before any paid plan call")
        generation.cancel(job)
        let reopened = StoryStore(rootURL: root)
        try check(reopened.jobs.isEmpty && reopened.castPhotoDraftFilename == filename, "Cancellation must preserve the photo draft for correction")
    }

    private static func castPhotoDraftRollback() throws {
        let root = try temporaryRoot("cast-photo-rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.setCastPhotoDraft("original.jpg"), "Original draft photo should reach disk")
        let manifest = root.appendingPathComponent("state.json")
        let saved = root.appendingPathComponent("state.saved.json")
        try FileManager.default.moveItem(at: manifest, to: saved)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        try Data("blocked".utf8).write(to: manifest.appendingPathComponent("sentinel"))
        try check(!store.setCastPhotoDraft("replacement.jpg"), "Unsaved cast photo replacement must report failure")
        try check(store.castPhotoDraftFilename == "original.jpg" && store.storageError != nil, "Photo draft must roll back its memory reference on save failure")
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.moveItem(at: saved, to: manifest)
        try check(StoryStore(rootURL: root).castPhotoDraftFilename == "original.jpg", "Failed photo replacement must preserve the durable original")
    }

    private static func failedPersistence() throws {
        let parent = try temporaryRoot("failure")
        defer { try? FileManager.default.removeItem(at: parent) }
        // A regular file at the storage-root path causes a deterministic write
        // failure even when the test runner has broad filesystem permissions.
        let blockedRoot = parent.appendingPathComponent("not-a-directory")
        try Data("occupied".utf8).write(to: blockedRoot)
        let store = StoryStore(rootURL: blockedRoot)
        let generation = StoryGeneration(store: store)
        let job = GenerationJob(kind: .newStory, idea: "Полный голосовой ответ")
        try check(!store.enqueue(job), "Enqueue must fail when its durable state cannot be written")
        try check(store.jobs.isEmpty && store.storageError != nil, "Failed enqueue must roll back memory and expose the storage error")
        let failedStart = generation.start(idea: "Ещё один полный ответ")
        if case .failed(let message) = failedStart {
            try check(!message.isEmpty, "A failed start must provide a visible explanation")
        } else {
            throw CheckFailure(description: "An unsaved new-story request must report failure, not silently return")
        }
        try check(store.jobs.isEmpty, "Generation must not start an unpersisted operation")
        try check(!store.start(try plan(), mascotStory: false), "Story creation must report a failed save")
        try check(store.stories.isEmpty && store.activeID == nil, "An unsaved story must not appear as created or become active")
    }

    private static func visitedNavigationAndInvalidation() throws {
        let root = try temporaryRoot("visited")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let id = UUID()
        try check(store.start(try plan(), mascotStory: false, id: id), "Navigation fixture should save")
        try check(store.updateStory(id) { $0.step = .act }, "Visited later stage should save")
        try check(store.updateStory(id) { $0.step = .find }, "Back navigation should save")
        try check(store.active?.step == .find && store.active?.maxVisitedStep == StoryStep.act.rawValue, "Going back must preserve access to already visited later cards")
        let reopened = StoryStore(rootURL: root)
        try check(reopened.active?.step == .find && reopened.active?.maxVisitedStep == StoryStep.act.rawValue, "Visited later cards must remain accessible after reopening")
        reopened.invalidate([.found, .build, .middle, .play, .ending], clearMiddle: true, clearEnding: true)
        try check(reopened.active?.maxVisitedStep == StoryStep.find.rawValue && StoryStore(rootURL: root).active?.maxVisitedStep == StoryStep.find.rawValue, "Invalidating a changed answer must persistently trim access to obsolete future cards")
    }

    private static func imageManifestFailurePreservesPriorImage() throws {
        let root = try temporaryRoot("image-transaction")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let id = UUID()
        try check(store.start(try plan(), mascotStory: false, id: id), "Image transaction fixture should save")
        try check(store.updateStory(id) {
            $0.step = .act
            $0.middleNarration = "Сохранённое продолжение"
            $0.endingNarration = "Сохранённый финал"
        }, "Existing narrative should save")
        let originalBytes = Data([0x10, 0x20, 0x30, 0x40])
        try store.saveImage(originalBytes, stage: .opening, sessionID: id)
        let oldName = try require(store.active?.imageFiles[ImageStage.opening.rawValue], "Missing initial illustration manifest entry")
        let imageDirectory = root.appendingPathComponent("Images", isDirectory: true)
        let oldImage = imageDirectory.appendingPathComponent(oldName)
        let manifest = root.appendingPathComponent("stories.json")
        let savedManifest = root.appendingPathComponent("stories.saved.json")
        // Keep image storage writable while making only the manifest commit fail.
        // A nonempty directory at the exact JSON path is deterministic, unlike chmod.
        try FileManager.default.moveItem(at: manifest, to: savedManifest)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        try Data("blocks replacement".utf8).write(to: manifest.appendingPathComponent("sentinel"))
        var replacementFailed = false
        do { try store.saveImage(Data([0x99, 0x88]), stage: .opening, sessionID: id) }
        catch { replacementFailed = true }
        try check(replacementFailed && store.storageError != nil, "Image replacement must report a failed manifest commit")
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName && (try Data(contentsOf: oldImage)) == originalBytes, "A failed manifest commit must preserve the previous image reference and bytes")
        try check(try FileManager.default.contentsOfDirectory(atPath: imageDirectory.path) == [oldName], "The uncommitted replacement image must be removed without deleting the prior image")
        store.invalidate([.opening], clearMiddle: true, clearEnding: true)
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName && (try Data(contentsOf: oldImage)) == originalBytes, "Failed invalidation must preserve the previous image and its manifest entry")
        try check(store.active?.middleNarration == "Сохранённое продолжение" && store.active?.endingNarration == "Сохранённый финал", "Failed invalidation must roll back narrative changes too")
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.moveItem(at: savedManifest, to: manifest)
        let reopened = StoryStore(rootURL: root)
        try check(reopened.active?.imageFiles[ImageStage.opening.rawValue] == oldName && (try Data(contentsOf: oldImage)) == originalBytes, "The intact earlier manifest must reopen with the original illustration")
        reopened.invalidate([.opening], clearMiddle: true, clearEnding: true)
        try check(reopened.active?.imageFiles[ImageStage.opening.rawValue] == nil && !FileManager.default.fileExists(atPath: oldImage.path), "Successful invalidation should remove the image only after committing its manifest")
        try check(StoryStore(rootURL: root).active?.imageFiles[ImageStage.opening.rawValue] == nil, "Successful image invalidation must survive reopening")
    }

    private static func redrawKeepsImageAndRejectsLateResults() async throws {
        let root = try temporaryRoot("image-redraw")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        try check(store.start(try plan(), mascotStory: false), "Redraw story should save")
        let storyID = try require(store.active?.id, "Missing redraw story")
        let oldBytes = Data([0x11, 0x22, 0x33])
        try store.saveImage(oldBytes, stage: .opening, sessionID: storyID)
        let original = try require(store.active, "Missing original illustrated story")
        let oldName = try require(original.imageFiles[ImageStage.opening.rawValue], "Missing old image name")
        let imageDirectory = root.appendingPathComponent("Images")
        let oldFile = imageDirectory.appendingPathComponent(oldName)
        generation.image(.opening, story: original)
        try check(store.jobs.isEmpty, "Ordinary image loading must not redraw an existing illustration")
        try check(generation.redrawImage(.opening, story: original) == .started, "Explicit redraw must start even when an illustration exists")
        let cancelled = try require(store.jobs.first, "Missing first redraw")
        OfflineAPI.controlledImages.insert(cancelled.id.uuidString)
        try check(generation.redrawImage(.opening, story: original) == .alreadyRunning, "Repeated redraw taps must attach to one pending job")
        try check(generation.retry(cancelled) == .alreadyRunning, "An image retry action must not duplicate live redraw")
        try await eventually("first redraw starts") { OfflineAPI.pendingImages[cancelled.id.uuidString] != nil }
        try check(OfflineAPI.imageSnapshots[cancelled.id.uuidString]?.count == 1, "Repeated redraw and retry must make exactly one paid image call")
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName && (try Data(contentsOf: oldFile)) == oldBytes, "Old illustration must remain visible during redraw")
        generation.cancel(cancelled)
        try check(store.jobs.isEmpty && store.active?.imageFiles[ImageStage.opening.rawValue] == oldName, "Cancelling redraw must keep the existing illustration")
        try check(StoryStore(rootURL: root).active?.imageFiles[ImageStage.opening.rawValue] == oldName, "Cancelled redraw must preserve old illustration after restart")
        try check(generation.redrawImage(.opening, story: original) == .started, "Explicit redraw may restart after cancellation")
        let stale = try require(store.jobs.first, "Missing replacement redraw")
        OfflineAPI.controlledImages.insert(stale.id.uuidString)
        try await eventually("replacement redraw starts") { OfflineAPI.pendingImages[stale.id.uuidString] != nil }
        try OfflineAPI.finishImage(cancelled, with: .success(Data([0xff])))
        for _ in 0..<15 { await Task.yield() }
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName && store.jobs.first?.id == stale.id, "A late cancelled image must not replace old art or retire the new redraw")
        try check(store.updateStory(storyID) { $0.castPhotoFilename = "new-cast-reference.jpg" }, "Changed photo reference should persist during redraw")
        try OfflineAPI.finishImage(stale, with: .success(Data([0xee])))
        try await eventually("stale redraw is retired") { store.jobs.isEmpty }
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName && (try Data(contentsOf: oldFile)) == oldBytes, "An image for an outdated cast must not replace saved art")
        let latest = try require(store.active, "Missing latest redraw snapshot")
        try check(generation.redrawImage(.opening, story: latest) == .started, "Latest cast must be eligible for a new redraw")
        let success = try require(store.jobs.first, "Missing final redraw")
        OfflineAPI.controlledImages.insert(success.id.uuidString)
        try await eventually("final redraw starts") { OfflineAPI.pendingImages[success.id.uuidString] != nil }
        let newBytes = Data([0x77, 0x88, 0x99])
        try OfflineAPI.finishImage(success, with: .success(newBytes))
        try await eventually("final redraw is committed") { store.jobs.isEmpty }
        let newName = try require(store.active?.imageFiles[ImageStage.opening.rawValue], "Missing replacement image")
        try check(newName != oldName && (try Data(contentsOf: imageDirectory.appendingPathComponent(newName))) == newBytes, "Successful redraw must atomically replace the image")
        try check(!FileManager.default.fileExists(atPath: oldFile.path), "Only a successful replacement may retire the old file")
        try check(StoryStore(rootURL: root).active?.imageFiles[ImageStage.opening.rawValue] == newName, "Committed redraw must survive restart")
    }

    private static func failedRedrawReplacementIsDurable() async throws {
        let root = try temporaryRoot("failed-redraw")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        try check(store.start(try plan(), mascotStory: false), "Failed-redraw story must save")
        let id = try require(store.active?.id, "Missing failure story")
        try store.saveImage(Data([0x12]), stage: .opening, sessionID: id)
        let original = try require(store.active, "Missing original failure illustration")
        let oldName = original.imageFiles[ImageStage.opening.rawValue]
        try check(generation.redrawImage(.opening, story: original) == .started, "First redraw should start")
        let failed = try require(store.jobs.first, "Missing failed redraw job")
        OfflineAPI.controlledImages.insert(failed.id.uuidString)
        try await eventually("redraw to fail starts") { OfflineAPI.pendingImages[failed.id.uuidString] != nil }
        try OfflineAPI.finishImage(failed, with: .failure(OfflineBoundary.unexpectedGeneration))
        try await eventually("redraw failure is saved") { store.jobs.first?.errorMessage != nil }
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName, "Image-service failure must keep the old illustration")
        generation.image(.opening, story: original)
        try check(store.jobs.count == 1 && store.jobs.first?.id == failed.id, "Normal display must not automatically retry a failed paid redraw")
        let manifest = root.appendingPathComponent("state.json")
        let saved = root.appendingPathComponent("state.saved.json")
        try FileManager.default.moveItem(at: manifest, to: saved)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        try Data("blocks save".utf8).write(to: manifest.appendingPathComponent("sentinel"))
        let blocked = generation.redrawImage(.opening, story: original)
        if case .failed(let message) = blocked { try check(!message.isEmpty, "Unpersisted redraw must show an error") }
        else { throw CheckFailure(description: "A redraw whose job cannot save must not start") }
        try check(store.jobs.count == 1 && store.jobs.first?.id == failed.id, "Failed enqueue must keep the previous failed image job")
        try check(!StoryBackgroundTransport.shared.discardedIDs.contains(failed.id.uuidString), "Failed enqueue must not retire the old transfer")
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName, "Failed job enqueue must keep the old illustration")
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.moveItem(at: saved, to: manifest)
        try check(generation.redrawImage(.opening, story: original) == .started, "A failed matching redraw must allow explicit fresh request")
        let replacement = try require(store.jobs.first, "Missing fresh redraw after failure")
        OfflineAPI.controlledImages.insert(replacement.id.uuidString)
        try check(replacement.id != failed.id && store.jobs.count == 1, "Only the durably saved fresh redraw should replace failed job")
        try check(StoryBackgroundTransport.shared.discardedIDs.contains(failed.id.uuidString), "Durable replacement must retire failed transfer")
        try check(generation.retry(failed) == .alreadyRunning, "A stale retry button must attach to the matching live redraw")
        try await eventually("fresh redraw after failure starts") { OfflineAPI.pendingImages[replacement.id.uuidString] != nil }
        try check(OfflineAPI.imageSnapshots[replacement.id.uuidString]?.count == 1, "Explicit redraw plus stale retry must send only one replacement image request")
        generation.cancel(replacement)
        try OfflineAPI.finishImage(replacement, with: .success(Data([0x99])))
        for _ in 0..<15 { await Task.yield() }
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == oldName, "Cancelling failed-image retry must keep the previous illustration")
    }

    private static func legacyCastRestartKeepsOriginalStory() async throws {
        let root = try temporaryRoot("legacy-cast-restart")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let originalIdea = "Ребёнок, папа, мама и сказочная героиня"
        let originalPhoto = "original-family.jpg"
        let nextPhoto = "unrelated-draft.jpg"
        let originalBytes = Data([0xff, 0xd8, 0x57])
        StoryPhotoStorage.fixtures[originalPhoto] = originalBytes
        StoryPhotoStorage.fixtures[nextPhoto] = Data([0xff, 0xd8, 0x88])
        defer {
            StoryPhotoStorage.fixtures.removeValue(forKey: originalPhoto)
            StoryPhotoStorage.fixtures.removeValue(forKey: nextPhoto)
        }
        try check(store.start(try plan(), mascotStory: false, initialIdea: originalIdea, castPhotoFilename: originalPhoto), "Legacy story with original cast should save")
        let oldID = try require(store.active?.id, "Missing legacy cast story")
        try store.saveImage(Data([0x10, 0x20]), stage: .opening, sessionID: oldID)
        let legacy = try require(store.active, "Missing illustrated legacy cast story")
        let legacyData = try encoded(legacy)
        let oldImage = try require(legacy.imageFiles[ImageStage.opening.rawValue], "Missing old cast image")
        store.castDraft = "Робот и динозаврик"
        try check(store.setCastPhotoDraft(nextPhoto), "A different home draft must persist")
        let generation = StoryGeneration(store: store)
        try check(generation.start(idea: legacy.initialIdea ?? "", castPhotoFilename: legacy.castPhotoFilename) == .started, "Legacy new-story action must start with explicit original cast")
        let job = try require(store.jobs.first, "Missing fresh cast job")
        OfflineAPI.controlledPlans.insert(job.id.uuidString)
        try check(job.idea == originalIdea && job.castPhotoFilename == originalPhoto && job.id != oldID, "Fresh job must use original story input/photo, not unrelated current draft")
        try await eventually("legacy cast restart reaches API") { OfflineAPI.pendingPlans[job.id.uuidString] != nil }
        try check(OfflineAPI.creationInputs[job.id.uuidString] == [originalIdea] && OfflineAPI.creationPhotos[job.id.uuidString] == [originalBytes], "Exactly the original cast and photo bytes reach the API")
        try check(try encoded(try require(store.stories.first { $0.id == oldID }, "Missing untouched old story")) == legacyData, "Starting a replacement story must not rewrite the previous story")
        try OfflineAPI.finishPlan(job, with: plan())
        try await eventually("legacy cast restart finishes") { store.jobs.isEmpty }
        let reopened = StoryStore(rootURL: root)
        try check(reopened.stories.count == 2 && reopened.active?.id == job.id, "Fresh story must coexist with the archived original")
        try check(reopened.active?.initialIdea == originalIdea && reopened.active?.castPhotoFilename == originalPhoto, "Fresh story retains original cast input and photo")
        try check(try encoded(try require(reopened.stories.first { $0.id == oldID }, "Missing original after restart")) == legacyData, "Original plan and image references remain byte-identical after restart")
        try check(try Data(contentsOf: root.appendingPathComponent("Images").appendingPathComponent(oldImage)) == Data([0x10, 0x20]), "Old illustration file must remain unchanged")
        try check(reopened.castDraft == "Робот и динозаврик" && reopened.castPhotoDraftFilename == nextPhoto, "The unrelated next-story draft must remain unchanged")
    }

    private static func castSnapshotChangesRejectOldJobs() throws {
        let base = StorySession(plan: try plan(), mascotStory: false)
        func replacing(_ story: StorySession, planChanges: [String: Any]) throws -> StorySession {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(story)) as! [String: Any]
            var storedPlan = object["plan"] as! [String: Any]
            for (key, value) in planChanges { storedPlan[key] = value }
            object["plan"] = storedPlan
            return try JSONDecoder().decode(StorySession.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let member: [String: Any] = ["id": "child", "name": "Original child", "aliases": ["the child"], "kind": "participant", "photoIndex": NSNull(), "photoRef": NSNull(), "visualDescription": "A cartoon child with curls."]
        let canonical = try replacing(base, planChanges: ["castRoster": [member]])
        var changedMember = member
        changedMember["name"] = "Corrected child"
        let newRoster = try replacing(canonical, planChanges: ["castRoster": [changedMember]])
        let newLegacyDescription = try replacing(canonical, planChanges: ["visualCharacter": "Corrected legacy appearance"])
        var newPhoto = canonical
        newPhoto.castPhotoFilename = "replacement-photo.jpg"
        let jobs = [GenerationJob.Kind.discovery, .build, .middle, .ending].map { GenerationJob(kind: $0, snapshot: canonical) }
            + [ImageStage.opening, .search, .found, .build, .middle, .play, .ending].map { GenerationJob(kind: .image, snapshot: canonical, imageStage: $0) }
        try check(jobs.allSatisfy { $0.matches(canonical) }, "Unchanged canonical cast must allow every matching text and image job")
        try check(jobs.allSatisfy { !$0.matches(newRoster) }, "A corrected canonical roster must invalidate old text and image results")
        try check(jobs.allSatisfy { !$0.matches(newLegacyDescription) }, "A corrected legacy appearance must invalidate old generation snapshots")
        try check(jobs.allSatisfy { !$0.matches(newPhoto) }, "A replacement cast photo must invalidate old text and image snapshots")
        let reopened = try JSONDecoder().decode(StorySession.self, from: JSONEncoder().encode(canonical))
        try check(reopened.plan.castRoster == canonical.plan.castRoster, "Canonical cast IDs, aliases and optional photo mappings must survive persistence")
    }

    private static func remoteResponseRetryRetainsIdentity() async throws {
        for retryViaStart in [false, true] {
            let root = try temporaryRoot("remote-response-retry")
            defer { try? FileManager.default.removeItem(at: root) }
            let original = StoryStore(rootURL: root)
            var job = GenerationJob(kind: .newStory, idea: "Рыцарь и фея ищут лодку")
            job.errorMessage = "Не удалось проверить готовность"
            job.resumeRemoteResponse = true
            try check(original.enqueue(job), "Known server response must persist as a recoverable job")
            let reopened = StoryStore(rootURL: root)
            let generation = StoryGeneration(store: reopened)
            OfflineAPI.controlledPlans.insert(job.id.uuidString)
            try check(reopened.jobs.first?.resumeRemoteResponse == true, "Server recovery flag survives relaunch")
            let result = retryViaStart ? generation.start(idea: job.idea!) : generation.retry(job)
            try check(result == .started, "Explicit resume accepts a known background response")
            try check(reopened.jobs.count == 1 && reopened.jobs.first?.id == job.id && reopened.jobs.first?.errorMessage == nil, "Resume keeps the original operation ID and clears the saved error")
            try check(generation.start(idea: job.idea!) == .alreadyRunning, "Repeated taps cannot create another job while checking the same result")
            try await eventually("known server response reaches resume boundary") { OfflineAPI.pendingPlans[job.id.uuidString] != nil }
            try check(OfflineAPI.creationInputs[job.id.uuidString] == [job.idea!], "Recovery keeps the exact original request identity and input")
            try OfflineAPI.finishPlan(job, with: plan())
            try await eventually("known server response commits") { reopened.jobs.isEmpty }
            try check(reopened.stories.count == 1 && reopened.activeID == job.id, "Recovered output commits once under the original story ID")
        }
    }

    private static func oldAttemptsStopAndLateResultsCannotWin() async throws {
        let root = try temporaryRoot("88-minute-attempt")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        var old = GenerationJob(kind: .newStory, idea: "Рыцарь ищет лодку")
        old.createdAt = Date().addingTimeInterval(-88 * 60)
        try check(store.enqueue(old), "Persist an 88-minute-old active attempt")
        StoryResponsePolling.recoverableIDs.insert(old.id.uuidString)
        let generation = StoryGeneration(store: store)
        generation.resume()
        try check(generation.busyJob == nil && store.jobs.first?.errorMessage != nil, "An expired restored attempt cannot show an endless spinner")
        try check(OfflineAPI.creationInputs[old.id.uuidString] == nil, "Expired restoration cannot silently submit a new generation")
        try check(store.jobs.first?.resumeRemoteResponse == true, "A known server ID remains explicitly recoverable after the hard limit")
        let failed = try require(store.jobs.first, "Keep expired job for explicit recovery")
        OfflineAPI.controlledPlans.insert(old.id.uuidString)
        try check(generation.retry(failed) == .started, "Explicit recovery starts a new bounded wait for the same server ID")
        try check(store.jobs.first?.attemptStartedAt != nil && store.jobs.first?.createdAt == old.createdAt, "New wait start is persisted without rewriting the original creation time")
        try check(generation.retry(failed) == .alreadyRunning, "A stale retry cannot reset a currently running wait budget")
        try await eventually("old server ID is resumed") { OfflineAPI.pendingPlans[old.id.uuidString] != nil }
        try OfflineAPI.finishPlan(old, with: plan())
        try await eventually("old server output commits") { store.jobs.isEmpty }
        try check(store.stories.count == 1 && store.activeID == old.id, "An explicit recovery commits the existing server response once")

        let secondRoot = try temporaryRoot("deadline-late-output")
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        let second = StoryStore(rootURL: secondRoot)
        let live = StoryGeneration(store: second)
        try check(live.start(idea: "Первая попытка") == .started, "Start a controlled slow request")
        let first = try require(second.jobs.first, "Missing controlled request")
        OfflineAPI.controlledPlans.insert(first.id.uuidString)
        try await eventually("slow request is in flight") { OfflineAPI.pendingPlans[first.id.uuidString] != nil }
        live.expireStalledJobs(now: first.createdAt.addingTimeInterval(301))
        try check(live.busyJob == nil && second.jobs.first?.errorMessage != nil, "The live watchdog releases the UI after the shared deadline")
        try check(live.start(idea: "Новая попытка") == .started, "A timed-out attempt does not block a fresh explicit request")
        let next = try require(second.jobs.first(where: { $0.errorMessage == nil }), "Missing fresh attempt")
        OfflineAPI.controlledPlans.insert(next.id.uuidString)
        try await eventually("fresh request is in flight") { OfflineAPI.pendingPlans[next.id.uuidString] != nil }
        try OfflineAPI.finishPlan(first, with: plan())
        for _ in 0..<20 { await Task.yield() }
        try check(second.stories.isEmpty && second.jobs.contains { $0.id == next.id }, "Late output after the watchdog cannot create a stale story or clear the next attempt")
        try OfflineAPI.finishPlan(next, with: plan())
        try await eventually("fresh request completes") { second.jobs.isEmpty }
        try check(second.stories.count == 1 && second.activeID == next.id, "Only the fresh request becomes the visible story")
    }

    private static func backgroundResumeReplacesOnlyLocalWaiter() async throws {
        let root = try temporaryRoot("background-local-waiter")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        try check(generation.start(idea: "Маша с папой ищут дракона") == .started, "Start a foreground request")
        let job = try require(store.jobs.first, "Missing background test job")
        OfflineAPI.controlledPlans.insert(job.id.uuidString)
        try await eventually("first local waiter starts") { OfflineAPI.pendingPlans[job.id.uuidString] != nil }
        let oldWaiter = try require(OfflineAPI.pendingPlans.removeValue(forKey: job.id.uuidString), "Missing stale waiter")
        generation.suspend()
        generation.suspend()
        generation.resume()
        generation.expireStalledJobs(now: job.createdAt.addingTimeInterval(88 * 60))
        try check(store.jobs.first?.suspendedAt != nil && store.jobs.first?.errorMessage == nil, "Suspension is persisted and cannot expire a server job in the background")
        try check(!StoryBackgroundTransport.shared.discardedIDs.contains(job.id.uuidString), "Backgrounding never discards the upload or server generation")
        generation.resumeAfterBackground()
        generation.resumeAfterBackground()
        try await eventually("replacement local waiter starts") { OfflineAPI.pendingPlans[job.id.uuidString] != nil }
        try check(store.jobs.count == 1 && store.jobs.first?.id == job.id, "Foreground recovery retains the exact operation and story IDs")
        try check(store.jobs.first?.suspendedAt == nil && store.jobs.first?.attemptStartedAt != nil, "Foreground retrieval has a durable fresh local wait")
        try check(OfflineAPI.creationInputs[job.id.uuidString]?.count == 2, "Two foreground entries replace the cancelled local waiter only once")
        oldWaiter.resume(returning: try plan())
        for _ in 0..<20 { await Task.yield() }
        try check(store.stories.isEmpty && store.jobs.first?.id == job.id, "An old suspended waiter's late output cannot commit or remove the live job")
        try OfflineAPI.finishPlan(job, with: plan())
        try await eventually("foreground recovery commits") { store.jobs.isEmpty }
        try check(store.stories.count == 1 && store.activeID == job.id, "The recovered local waiter commits once")

        let secondRoot = try temporaryRoot("background-process-restart")
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        let original = StoryStore(rootURL: secondRoot)
        var old = GenerationJob(kind: .newStory, idea: "Та же сказка после долгого перерыва")
        old.createdAt = Date().addingTimeInterval(-88 * 60)
        old.suspendedAt = old.createdAt.addingTimeInterval(5)
        try check(original.enqueue(old), "Persist a suspended 88-minute-old job")
        StoryResponsePolling.recoverableIDs.insert(old.id.uuidString)
        let reopened = StoryStore(rootURL: secondRoot)
        let restored = StoryGeneration(store: reopened)
        OfflineAPI.controlledPlans.insert(old.id.uuidString)
        restored.resumeAfterBackground()
        try await eventually("old background result is checked automatically") { OfflineAPI.pendingPlans[old.id.uuidString] != nil }
        try check(reopened.jobs.first?.errorMessage == nil && reopened.jobs.first?.createdAt == old.createdAt, "Long suspension triggers real recovery instead of a timeout before retrieval")
        try OfflineAPI.finishPlan(old, with: plan())
        try await eventually("old background story commits") { reopened.jobs.isEmpty }
        try check(reopened.stories.count == 1 && reopened.activeID == old.id, "Relaunch recovers the original story without another user tap")
    }

    private static func backgroundImageWaiterCannotOverwriteRecoveredArt() async throws {
        let root = try temporaryRoot("background-image")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.start(try plan(), mascotStory: false), "Persist an image recovery fixture")
        let story = try require(store.active, "Missing image recovery story")
        let generation = StoryGeneration(store: store)
        generation.image(.opening, story: story)
        let job = try require(store.jobs.first, "Missing pending illustration")
        OfflineAPI.controlledImages.insert(job.id.uuidString)
        try await eventually("first image waiter starts") { OfflineAPI.pendingImages[job.id.uuidString] != nil }
        let stale = try require(OfflineAPI.pendingImages.removeValue(forKey: job.id.uuidString), "Missing old image waiter")
        generation.suspend()
        try check(store.jobs.first?.suspendedAt != nil && !StoryBackgroundTransport.shared.discardedIDs.contains(job.id.uuidString), "Backgrounding preserves the image upload and durable job")
        generation.resumeAfterBackground()
        generation.resumeAfterBackground()
        try await eventually("image waiter reattaches") { OfflineAPI.pendingImages[job.id.uuidString] != nil }
        try check(store.jobs.first?.id == job.id && OfflineAPI.imageSnapshots[job.id.uuidString]?.count == 2, "Foreground reattaches exactly once under the same image operation ID")
        stale.resume(returning: Data([0x99]))
        for _ in 0..<20 { await Task.yield() }
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] == nil && store.jobs.first?.id == job.id, "A late suspended image waiter cannot commit or remove the live job")
        let bytes = Data([0x11, 0x22, 0x33])
        try OfflineAPI.finishImage(job, with: .success(bytes))
        try await eventually("recovered image commits") { store.jobs.isEmpty }
        let filename = try require(store.active?.imageFiles[ImageStage.opening.rawValue], "Missing recovered illustration")
        try check(try Data(contentsOf: root.appendingPathComponent("Images").appendingPathComponent(filename)) == bytes, "The foreground waiter commits the recovered image bytes once")
    }

    private static func passportsAndInspectionRules() throws {
        let dragon = StoryCharacterPassport(id: "dragon", name: "Дракончик", aliases: ["Тоша"], appearance: "Small green dragon, cream belly, two curved horns", clothing: "One red scarf, no shoes", distinctiveDetails: "Purple wings and three yellow tail spots")
        let direction = StoryArtDirection(newCharacters: [dragon], visibleCharacterIDs: [dragon.id], outfitChanges: [])
        try check(StoryArtRules.merged(direction, with: [], initialCast: []) == [dragon], "An encounter dragon gets a full stable passport")
        let duplicated = StoryArtDirection(newCharacters: [dragon, dragon], visibleCharacterIDs: [dragon.id], outfitChanges: [])
        try check(StoryArtRules.merged(duplicated, with: [], initialCast: []) == nil, "Duplicate passport IDs are rejected even if the descriptions agree")
        let twin = StoryCharacterPassport(id: "other-dragon", name: "Тоша", aliases: [], appearance: dragon.appearance, clothing: dragon.clothing, distinctiveDetails: dragon.distinctiveDetails)
        try check(StoryArtRules.merged(.init(newCharacters: [twin], visibleCharacterIDs: [dragon.id], outfitChanges: []), with: [dragon], initialCast: []) == nil, "An existing alias cannot become a second dragon")
        let changed = StoryCharacterPassport(id: dragon.id, name: dragon.name, aliases: dragon.aliases, appearance: dragon.appearance, clothing: "A blue shirt", distinctiveDetails: dragon.distinctiveDetails)
        try check(StoryArtRules.merged(.init(newCharacters: [changed], visibleCharacterIDs: [dragon.id], outfitChanges: []), with: [dragon], initialCast: []) == nil, "A later scene cannot silently rewrite fixed clothing")
        try check(StoryArtRules.merged(.init(newCharacters: [], visibleCharacterIDs: [dragon.id, dragon.id], outfitChanges: []), with: [dragon], initialCast: []) == nil, "The scene cast cannot contain the same character twice")
        let dressed = StoryArtDirection(newCharacters: [], visibleCharacterIDs: [dragon.id], outfitChanges: [.init(characterID: dragon.id, clothing: "A blue raincoat over the red scarf", storyReason: "The family explicitly said the dragon put on a raincoat")])
        try check(StoryArtRules.merged(dressed, with: [dragon], initialCast: []) == [dragon], "An explicit scene outfit leaves the original passport unchanged")
        func report(_ count: Int, clothing: Bool = true, extra: Bool = false) -> StoryImageInspection {
            .init(passed: true, characters: [.init(id: dragon.id, count: count, matchesAppearance: true, matchesClothing: clothing)], unexpectedCharacters: extra, issues: [])
        }
        try check(report(1).accepts(direction), "A matching single dragon can pass")
        try check(!report(2).accepts(direction) && !report(0).accepts(direction), "A model's passed=true cannot override duplicate or missing counts")
        try check(!report(1, clothing: false).accepts(direction) && !report(1, extra: true).accepts(direction), "Wrong clothing and unlisted characters fail closed")
    }

    private static func verifiedSamplesAndBoundedCorrection() async throws {
        let root = try temporaryRoot("verified-character-samples")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.start(try plan(), mascotStory: false), "Persist a sample story")
        let story = try require(store.active, "Missing sample story")
        let generation = StoryGeneration(store: store)
        generation.image(.opening, story: story)
        let first = try require(store.jobs.first, "Missing first sampled illustration")
        OfflineAPI.inspectionRejections[first.id.uuidString] = 1
        try await eventually("one correction passes verification") { store.jobs.isEmpty }
        try check(OfflineAPI.imageSnapshots[first.id.uuidString]?.count == 2 && OfflineAPI.inspectionCalls[first.id.uuidString] == 2, "One rejected duplicate causes exactly one correction and recheck")
        let saved = try require(store.active, "Missing checked story")
        let passport = try require(saved.characterPassports?.first, "Missing saved encounter passport")
        let reference = try require(saved.characterReferences?[passport.id], "Missing pinned reference")
        let referenceFile = root.appendingPathComponent("Images").appendingPathComponent(reference.filename)
        let originalBytes = try Data(contentsOf: referenceFile)
        try check(StoryStore(rootURL: root).active?.characterReferences?[passport.id] == reference, "The pinned reference and passport survive a process restart")
        generation.image(.search, story: saved)
        let next = try require(store.jobs.first, "Missing following scene")
        try await eventually("following scene uses pinned artwork") { store.jobs.isEmpty }
        try check(OfflineAPI.referenceBytes[next.id.uuidString]?.first == [originalBytes], "The next image receives the original checked image bytes as its design reference")
        try check(store.active?.characterReferences?[passport.id] == reference, "Later images cannot replace the first checked character sample")
        store.invalidate([.opening, .search])
        try check(FileManager.default.fileExists(atPath: referenceFile.path) && (try Data(contentsOf: referenceFile)) == originalBytes, "Editing/replaying an earlier card cannot delete its pinned character sample")

        let current = try require(store.active, "Missing story after invalidation")
        try store.saveImage(Data([0x77]), stage: .opening, sessionID: current.id)
        let previousName = try require(store.active?.imageFiles[ImageStage.opening.rawValue], "Missing prior visible picture")
        try check(generation.redrawImage(.opening, story: try require(store.active, "Missing redraw story")) == .started, "Start checked replacement")
        let failed = try require(store.jobs.first, "Missing failing replacement")
        OfflineAPI.inspectionRejections[failed.id.uuidString] = 2
        try await eventually("two objections still reveal the image") { store.jobs.isEmpty }
        try check(OfflineAPI.imageSnapshots[failed.id.uuidString]?.count == 2 && OfflineAPI.inspectionCalls[failed.id.uuidString] == 2, "There is no unbounded correction loop")
        try check(store.active?.imageFiles[ImageStage.opening.rawValue] != previousName && store.active?.characterReferences?[passport.id] == reference, "The finished replacement is shown without changing the permanent checked sample")
        try check(failed.operationIDs.allSatisfy { StoryBackgroundTransport.shared.discardedIDs.contains($0) }, "Completion cleans every art/draw/check child operation")
    }

    private static func qualityAdviceNeverHidesFinishedArt() async throws {
        for failure in ["two-objections", "inspection-unavailable", "correction-unavailable"] {
            let root = try temporaryRoot(failure)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = StoryStore(rootURL: root)
            try check(store.start(try plan(), mascotStory: false), "Persist quality fallback story")
            let generation = StoryGeneration(store: store)
            generation.image(.opening, story: try require(store.active, "Missing fallback story"))
            let job = try require(store.jobs.first, "Missing fallback image")
            OfflineAPI.inspectionRejections[job.id.uuidString] = 2
            if failure == "inspection-unavailable" { OfflineAPI.inspectionFailures.insert(job.id.uuidString) }
            if failure == "correction-unavailable" { OfflineAPI.correctionFailures.insert(job.id.uuidString) }
            try await eventually("quality advice cannot block the finished picture") { store.jobs.isEmpty }
            let saved = try require(StoryStore(rootURL: root).active, "Missing persisted fallback")
            try check(saved.imageFiles["opening"] != nil && saved.characterPassports?.isEmpty == false, "An unapproved picture and its passports survive relaunch")
            try check(saved.characterReferences?.isEmpty != false, "An unapproved candidate must not become the fixed character sample")
            let expectedChecks = failure == "two-objections" ? 2 : 1
            try check(OfflineAPI.inspectionCalls[job.id.uuidString] == expectedChecks, "No repeated checking or endless correction is allowed")
        }
    }

    private static func legacyRejectedArtRestoresWithoutGeneration() async throws {
        let root = try temporaryRoot("legacy-rejected-picture")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.start(try plan(), mascotStory: false), "Persist legacy rejected story")
        let story = try require(store.active, "Missing legacy story")
        var job = GenerationJob(kind: .image, snapshot: story, imageStage: .opening)
        job.errorMessage = StoryAIError.illustrationRejected.localizedDescription
        job.createdAt = Date().addingTimeInterval(-3600)
        job.attemptStartedAt = job.createdAt
        try check(store.enqueue(job), "Persist the earlier build's quality error")
        let generation = StoryGeneration(store: store)
        generation.resume()
        for _ in 0..<10 { await Task.yield() }
        try check(store.jobs.count == 1 && OfflineAPI.imageSnapshots[job.id.uuidString] == nil, "Missing cache must not submit any paid generation")
        let bytes = Data([0x81, 0x82])
        OfflineAPI.cachedImages[job.id.uuidString + "-draw-1"] = bytes
        generation.resume()
        try await eventually("restore the already paid picture locally") { store.jobs.isEmpty }
        let saved = try require(store.active, "Missing restored story")
        let file = try require(saved.imageFiles["opening"], "Missing restored artwork")
        try check(try Data(contentsOf: root.appendingPathComponent("Images").appendingPathComponent(file)) == bytes, "Restore the exact last cached image, regardless of the old deadline")
        try check(OfflineAPI.imageSnapshots[job.id.uuidString] == nil && OfflineAPI.inspectionCalls[job.id.uuidString] == nil, "Restoration never calls drawing or inspection")
        try check(saved.characterReferences?.isEmpty != false, "Legacy rejected art is displayed without pinning an unverified sample")
    }

    private static func illustrationQueuePinsBeforeNextScene() async throws {
        let root = try temporaryRoot("serial-image-design")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.start(try plan(), mascotStory: false), "Persist image queue fixture")
        let story = try require(store.active, "Missing image queue story")
        let generation = StoryGeneration(store: store)
        generation.image(.opening, story: story)
        let first = try require(store.jobs.first, "Missing held first image")
        OfflineAPI.controlledImages.insert(first.id.uuidString)
        try await eventually("first image is rendering") { OfflineAPI.pendingImages[first.id.uuidString] != nil }
        generation.image(.search, story: story)
        let queued = try require(store.jobs.first(where: { $0.imageStage == .search }), "Missing queued scene")
        try check(queued.attemptStartedAt == nil && OfflineAPI.imageSnapshots[queued.id.uuidString] == nil, "A later scene waits for the first character sample without starting its timeout")
        generation.suspend()
        let oldWaiter = try require(OfflineAPI.pendingImages.removeValue(forKey: first.id.uuidString), "Missing suspended image waiter")
        generation.resumeAfterBackground()
        try check(store.jobs.first(where: { $0.id == queued.id })?.attemptStartedAt == nil, "Returning from background does not start the queued scene's time budget")
        try await eventually("first scene reattaches") { OfflineAPI.pendingImages[first.id.uuidString] != nil }
        oldWaiter.resume(returning: Data([0x99]))
        try OfflineAPI.finishImage(first, with: .success(Data([0x44])))
        try await eventually("queued scene finishes after sample pin") { store.jobs.isEmpty }
        try check(OfflineAPI.referenceBytes[queued.id.uuidString]?.first == [Data([0x44])], "The queued scene uses the verified first scene, including across suspension")
    }

    private static func inspectionSurvivesBackgroundWithoutLateCommit() async throws {
        let root = try temporaryRoot("suspended-inspection")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.start(try plan(), mascotStory: false), "Persist inspection suspension fixture")
        let generation = StoryGeneration(store: store)
        generation.image(.opening, story: try require(store.active, "Missing inspected story"))
        let job = try require(store.jobs.first, "Missing inspection job")
        OfflineAPI.heldInspections.insert(job.id.uuidString)
        try await eventually("candidate reaches inspection") { OfflineAPI.pendingInspections[job.id.uuidString] != nil }
        try check(store.active?.imageFiles.isEmpty == true && store.active?.characterReferences == nil, "An unverified draft is neither shown nor pinned")
        let old = try require(OfflineAPI.pendingInspections.removeValue(forKey: job.id.uuidString), "Missing suspended check")
        let direction = try require(store.active?.artDirections?[ImageStage.opening.rawValue], "Art metadata must be durable before checking")
        generation.suspend()
        generation.resumeAfterBackground()
        try await eventually("same check operation reattaches") { OfflineAPI.pendingInspections[job.id.uuidString] != nil }
        try check(OfflineAPI.preparedDirections[job.id.uuidString + "-art"] == 1, "Resume uses saved passports and scene cast instead of replanning the characters")
        let pass = StoryImageInspection(passed: true, characters: direction.visibleCharacterIDs.map { .init(id: $0, count: 1, matchesAppearance: true, matchesClothing: true) }, unexpectedCharacters: false, issues: [])
        old.resume(returning: pass)
        for _ in 0..<20 { await Task.yield() }
        try check(store.active?.imageFiles.isEmpty == true && store.jobs.first?.id == job.id, "A stale inspection callback cannot reveal a draft or clear the resumed operation")
        let live = try require(OfflineAPI.pendingInspections.removeValue(forKey: job.id.uuidString), "Missing live check")
        live.resume(returning: pass)
        try await eventually("resumed inspection commits") { store.jobs.isEmpty }
        try check(store.active?.imageFiles.count == 1 && store.active?.characterReferences?.isEmpty == false, "Only the resumed successful check commits and pins artwork")
    }

    private static func referenceSaveFailureRollsBackTogether() throws {
        let root = try temporaryRoot("reference-save-rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        try check(store.start(try plan(), mascotStory: false), "Persist reference transaction fixture")
        let id = try require(store.active?.id, "Missing reference story")
        try store.saveImage(Data([0x12]), stage: .opening, sessionID: id)
        let oldName = try require(store.active?.imageFiles[ImageStage.opening.rawValue], "Missing previous image")
        let passport = StoryCharacterPassport(id: "dragon", name: "Dragon", aliases: [], appearance: "Green with two horns", clothing: "Red scarf", distinctiveDetails: "Purple wings")
        let direction = StoryArtDirection(newCharacters: [passport], visibleCharacterIDs: [passport.id], outfitChanges: [])
        let manifest = root.appendingPathComponent("stories.json")
        let backup = root.appendingPathComponent("stories.saved.json")
        try FileManager.default.moveItem(at: manifest, to: backup)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        try Data([1]).write(to: manifest.appendingPathComponent("blocked"))
        var failed = false
        do { try store.saveImage(Data([0x33]), stage: .opening, sessionID: id, verifiedDirection: direction) } catch { failed = true }
        try check(failed && store.active?.imageFiles[ImageStage.opening.rawValue] == oldName && store.active?.characterReferences == nil, "A failed manifest keeps the prior picture and cannot pin an uncommitted reference")
        try check(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path) == [oldName], "Both uncommitted picture and reference files are cleaned together")
    }

    private static func failedErrorSaveCannotLoopGeneration() async throws {
        let root = try temporaryRoot("failed-error-save")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StoryStore(rootURL: root)
        let generation = StoryGeneration(store: store)
        try check(generation.start(idea: "Полный рассказ для сохранения") == .started, "Start a durable disk-failure fixture")
        let job = try require(store.jobs.first, "Missing disk-failure job")
        OfflineAPI.controlledPlans.insert(job.id.uuidString)
        try await eventually("fixture reaches API") { OfflineAPI.pendingPlans[job.id.uuidString] != nil }
        let state = root.appendingPathComponent("state.json")
        try FileManager.default.moveItem(at: state, to: root.appendingPathComponent("state.backup"))
        for name in ["state.json", "stories.json"] {
            let blocked = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
            try Data([1]).write(to: blocked.appendingPathComponent("blocked"))
        }
        try OfflineAPI.finishPlan(job, with: plan())
        try await eventually("disk failure becomes visible") { store.storageError != nil }
        for _ in 0..<30 { await Task.yield() }
        try check(OfflineAPI.creationInputs[job.id.uuidString]?.count == 1 && OfflineAPI.pendingPlans[job.id.uuidString] == nil, "Failure to save the error cannot silently rerun the same generation")
        try check(store.jobs.first?.id == job.id && store.stories.isEmpty, "The original durable job is retained for explicit storage recovery")
    }

    static func main() async {
        do {
            try legacyDecoding()
            try persistenceRoundTrip()
            try matchingDependencies()
            try castSnapshotChangesRejectOldJobs()
            try await queueDedupeAndNavigation()
            try failedPersistence()
            try castPhotoDraftRollback()
            try visitedNavigationAndInvalidation()
            try imageManifestFailurePreservesPriorImage()
            try await backgroundCommitTargetsSnapshot()
            try await staleCompletionIsDiscarded()
            try await recoveredPendingJobResumesOnce()
            try await failedCreationCanStartAgainWithReviewedDraft()
            try await restoredCreationIsExplicitlyResumed()
            try await cancelledCreationCannotReplaceNextAttempt()
            try await castPhotoSurvivesRestartRetryAndReplay()
            try await missingCastPhotoFailsBeforeAPI()
            try await redrawKeepsImageAndRejectsLateResults()
            try await failedRedrawReplacementIsDurable()
            try await legacyCastRestartKeepsOriginalStory()
            try await remoteResponseRetryRetainsIdentity()
            try await oldAttemptsStopAndLateResultsCannotWin()
            try await backgroundResumeReplacesOnlyLocalWaiter()
            try await backgroundImageWaiterCannotOverwriteRecoveredArt()
            try passportsAndInspectionRules()
            try await verifiedSamplesAndBoundedCorrection()
            try await qualityAdviceNeverHidesFinishedArt()
            try await legacyRejectedArtRestoresWithoutGeneration()
            try await illustrationQueuePinsBeforeNextScene()
            try await inspectionSurvivesBackgroundWithoutLateCommit()
            try referenceSaveFailureRollsBackTogether()
            try await failedErrorSaveCannotLoopGeneration()
            print("PASS: \(assertionCount) assertions against production StoryModels and StoryGeneration, including controlled illustration verification, correction and recovery")
            print("Scope: JSON migration, transcript/photo references, persistence, job dependencies, dedupe, visited navigation, transactional image files, disk failures and async stale-result/recovery handling. UI, media encoding and iOS background URLSession behavior are not exercised. No API, simulator or phone used.")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }
}
