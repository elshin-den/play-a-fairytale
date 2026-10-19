import Foundation
import SwiftUI
import UIKit

struct StoryCastMember: Codable, Equatable {
    let id: String
    let name: String
    let aliases: [String]
    let kind: String
    let photoIndex: Int?
    let photoRef: String?
    let visualDescription: String
}

struct StoryCharacterPassport: Codable, Equatable {
    let id: String
    let name: String
    let aliases: [String]
    let appearance: String
    let clothing: String
    let distinctiveDetails: String
}

struct StoryOutfitChange: Codable, Equatable {
    let characterID: String
    let clothing: String
    let storyReason: String
}

struct StoryArtDirection: Codable, Equatable {
    let newCharacters: [StoryCharacterPassport]
    let visibleCharacterIDs: [String]
    let outfitChanges: [StoryOutfitChange]
}

struct StoryCharacterReference: Codable, Equatable {
    let filename: String
    let characterIDs: [String]
}

struct StoryImageReference {
    let filename: String
    let characterIDs: [String]
    let bytes: Data
}

struct StoryImageInspection: Codable {
    struct Character: Codable {
        let id: String
        let count: Int
        let matchesAppearance: Bool
        let matchesClothing: Bool
    }
    let passed: Bool
    let characters: [Character]
    let unexpectedCharacters: Bool
    let issues: [String]

    func accepts(_ direction: StoryArtDirection) -> Bool {
        let expected = Set(direction.visibleCharacterIDs)
        return passed && !unexpectedCharacters && issues.isEmpty
            && characters.count == expected.count && Set(characters.map(\.id)) == expected
            && characters.allSatisfy { $0.count == 1 && $0.matchesAppearance && $0.matchesClothing }
    }
}

enum StoryArtRules {
    static func key(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU"))
    }
    static func merged(_ direction: StoryArtDirection, with existing: [StoryCharacterPassport], initialCast: [StoryCastMember]) -> [StoryCharacterPassport]? {
        var result = existing
        var incomingIDs = Set<String>()
        for passport in direction.newCharacters {
            guard incomingIDs.insert(key(passport.id)).inserted else { return nil }
            if let old = result.first(where: { key($0.id) == key(passport.id) }) {
                guard old == passport else { return nil }
            } else { result.append(passport) }
        }
        var ids = Set<String>()
        var owners: [String: String] = [:]
        for passport in result {
            guard !passport.id.isEmpty, passport.id.count <= 80,
                  passport.id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }),
                  ids.insert(key(passport.id)).inserted,
                  [passport.name, passport.appearance, passport.clothing, passport.distinctiveDetails].allSatisfy({ !key($0).isEmpty }) else { return nil }
            for alias in [passport.name] + passport.aliases {
                let name = key(alias)
                guard !name.isEmpty, owners[name] == nil || owners[name] == passport.id else { return nil }
                owners[name] = passport.id
            }
        }
        // The family is the same cast, rather than another set of photo people.
        for member in initialCast {
            guard let passport = result.first(where: { $0.id == member.id }), key(passport.name) == key(member.name) else { return nil }
            for alias in [member.name] + member.aliases {
                if let owner = owners[key(alias)], owner != member.id { return nil }
            }
        }
        let visible = direction.visibleCharacterIDs
        guard !visible.isEmpty, Set(visible).count == visible.count,
              visible.allSatisfy({ id in result.contains { $0.id == id } }) else { return nil }
        var changed = Set<String>()
        for change in direction.outfitChanges {
            guard visible.contains(change.characterID), changed.insert(change.characterID).inserted,
                  !key(change.clothing).isEmpty, !key(change.storyReason).isEmpty else { return nil }
        }
        return result
    }
}

struct StoryPlan: Codable {
    let title: String
    let introduction: String
    let findTask: String?
    let buildTask: String?
    let playTask: String?
    let parentHint: String
    let openingScene: String
    let foundScene: String?
    let middleScene: String?
    let finalScene: String?
    let dynamicActivities: Bool?
    let visualCharacter: String?
    let castRoster: [StoryCastMember]?
    let storyGoal: String?
    let constructionPurpose: String?
    let firstClue: String?
    let secondClue: String?
    let gentleObstacle: String?
    let returningDetail: String?
    let findNarration: String?
    let foundNarration: String?
    let buildNarration: String?
    let playNarration: String?
    let searchScene: String?
    let buildScene: String?
    let playScene: String?
    let routeA: StoryRoute?
    let routeB: StoryRoute?
    let storyBible: String?
    let userFacts: [String]?
}

struct StoryRoute: Codable {
    let label: String
    let findNarration: String
    let findTask: String
    let searchScene: String
}

struct DiscoveryBeat: Codable, Equatable {
    let foundNarration: String
    let buildNarration: String
    let buildTask: String
    let constructionPurpose: String
    let foundScene: String
    let buildScene: String
    let userFacts: [String]?
}

struct BuildBeat: Codable, Equatable {
    let middleNarration: String
    let playNarration: String
    let playTask: String
    let middleScene: String
    let playScene: String
    let choiceA: String
    let choiceB: String
    let userFacts: [String]?
}

struct EndingBeat: Codable {
    let narration: String
    let finalScene: String
    let userFacts: [String]?
}

enum StoryStep: Int, Codable, CaseIterable {
    case opening = 1
    case find
    case found
    case build
    case reveal
    case act
    case ending
}

enum ImageStage: String, Codable {
    case opening, search, found, build, middle, play, ending
    static let ordered: [ImageStage] = [.opening, .search, .found, .build, .middle, .play, .ending]
}

struct StorySession: Codable, Identifiable {
    let id: UUID
    let startedAt: Date
    let plan: StoryPlan
    var mascotStory: Bool?
    var initialIdea: String?
    var castPhotoFilename: String?
    var step: StoryStep
    var maxVisitedStep: Int?
    var foundItems = ""
    var construction = ""
    var childLine = ""
    var endingIdea = ""
    var finalResponse: String?
    var routeIndex: Int?
    var endingChoiceIndex: Int?
    var middleNarration = ""
    var endingNarration = ""
    var discoveryBeat: DiscoveryBeat?
    var buildBeat: BuildBeat?
    var finalSceneOverride: String?
    var foundPhotoFilename: String?
    var constructionPhotoFilename: String?
    var endingFacts: [String]?
    var imageFiles: [String: String] = [:]
    var completedAt: Date?
    var characterPassports: [StoryCharacterPassport]?
    var characterReferences: [String: StoryCharacterReference]?
    var artDirections: [String: StoryArtDirection]?

    var title: String { plan.title }
    var isComplete: Bool { completedAt != nil }
    var usesDynamicActivities: Bool { plan.dynamicActivities == true }
    var activeRoute: StoryRoute? {
        guard let routeIndex else { return nil }
        return routeIndex == 0 ? plan.routeA : plan.routeB
    }
    var findNarrationText: String { activeRoute?.findNarration ?? plan.findNarration ?? "" }
    var findTaskText: String { activeRoute?.findTask ?? plan.findTask ?? "" }
    var searchSceneText: String { activeRoute?.searchScene ?? plan.searchScene ?? "" }
    var endingChoiceText: String {
        guard let endingChoiceIndex, let buildBeat else { return "" }
        return endingChoiceIndex == 0 ? buildBeat.choiceA : buildBeat.choiceB
    }
    var foundNarrationText: String { discoveryBeat?.foundNarration ?? plan.foundNarration ?? "" }
    var buildNarrationText: String { discoveryBeat?.buildNarration ?? plan.buildNarration ?? "" }
    var buildTaskText: String { discoveryBeat?.buildTask ?? plan.buildTask ?? "" }
    var playNarrationText: String { buildBeat?.playNarration ?? plan.playNarration ?? "" }
    var playTaskText: String { buildBeat?.playTask ?? plan.playTask ?? "" }

    func illustrationScene(_ stage: ImageStage) -> String {
        switch stage {
        case .opening: return plan.openingScene + "\n" + plan.introduction
        case .search: return searchSceneText + "\n" + findNarrationText
        case .found: return (discoveryBeat?.foundScene ?? plan.foundScene ?? "") + "\n" + foundNarrationText
        case .build: return (discoveryBeat?.buildScene ?? plan.buildScene ?? "") + "\n" + buildNarrationText
        case .middle: return (buildBeat?.middleScene ?? plan.middleScene ?? "") + "\n" + middleNarration
        case .play: return (buildBeat?.playScene ?? plan.playScene ?? "") + "\n" + playNarrationText
        case .ending: return (finalSceneOverride ?? plan.finalScene ?? "") + "\n" + endingNarration
        }
    }

    func artHistory(before stage: ImageStage) -> [String: StoryArtDirection] {
        let earlier = Set(ImageStage.ordered.prefix(while: { $0 != stage }).map(\.rawValue))
        return (artDirections ?? [:]).filter { earlier.contains($0.key) }
    }

    init(plan: StoryPlan, mascotStory: Bool, initialIdea: String? = nil, castPhotoFilename: String? = nil, id: UUID = UUID()) {
        self.id = id
        startedAt = Date()
        self.plan = plan
        self.mascotStory = mascotStory
        self.initialIdea = initialIdea
        self.castPhotoFilename = castPhotoFilename
        step = .opening
    }
}

@MainActor
final class StoryStore: ObservableObject {
    static let shared = StoryStore()
    @Published private(set) var stories: [StorySession] = []
    @Published private(set) var storageError: String?
    @Published var activeID: UUID? { didSet { persistState() } }
    @Published var castDraft = "" { didSet { persistState() } }
    @Published private(set) var castPhotoDraftFilename: String?
    @Published private(set) var draftID = UUID()
    @Published private(set) var jobs: [GenerationJob] = []

    private let root: URL
    private let libraryURL: URL
    private let imageDirectory: URL
    private let stateURL: URL

    init(rootURL: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = rootURL ?? base.appendingPathComponent("PlayFairytale", isDirectory: true)
        libraryURL = root.appendingPathComponent("stories.json")
        imageDirectory = root.appendingPathComponent("Images", isDirectory: true)
        stateURL = root.appendingPathComponent("state.json")
        try? FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: libraryURL),
           let saved = try? JSONDecoder().decode([StorySession].self, from: data) {
            stories = saved
        }
        if let data = try? Data(contentsOf: stateURL),
           let state = try? JSONDecoder().decode(StorySavedState.self, from: data) {
            activeID = state.activeID
            castDraft = state.castDraft
            castPhotoDraftFilename = state.castPhotoDraftFilename
            draftID = state.draftID
            jobs = state.jobs
        }
    }

    var active: StorySession? { stories.first { $0.id == activeID } }

    @discardableResult
    func start(_ plan: StoryPlan, mascotStory: Bool, initialIdea: String? = nil, castPhotoFilename: String? = nil, id: UUID = UUID()) -> Bool {
        let session = StorySession(plan: plan, mascotStory: mascotStory, initialIdea: initialIdea, castPhotoFilename: castPhotoFilename, id: id)
        if stories.contains(where: { $0.id == id }) { return true }
        let updated = [session] + stories
        guard persist(updated) else { return false }
        stories = updated
        activeID = session.id
        return true
    }

    func open(_ id: UUID) { activeID = id }
    func goHome() { activeID = nil }

    func replay(_ session: StorySession) {
        start(session.plan, mascotStory: session.mascotStory ?? true, initialIdea: session.initialIdea, castPhotoFilename: session.castPhotoFilename)
    }

    /// Photo files can also belong to saved stories or jobs; this changes only
    /// the draft reference. Replacing or removing it must not delete those files.
    @discardableResult
    func setCastPhotoDraft(_ filename: String?) -> Bool {
        let previous = castPhotoDraftFilename
        castPhotoDraftFilename = filename
        guard persistState() else { castPhotoDraftFilename = previous; return false }
        return true
    }

    func updateActive(_ change: (inout StorySession) -> Void) {
        guard let id = activeID else { return }
        updateStory(id, change)
    }

    @discardableResult
    func updateStory(_ id: UUID, _ change: (inout StorySession) -> Void) -> Bool {
        guard let index = stories.firstIndex(where: { $0.id == id }) else { return false }
        var updated = stories
        if updated[index].maxVisitedStep == nil { updated[index].maxVisitedStep = updated[index].step.rawValue }
        change(&updated[index])
        updated[index].maxVisitedStep = max(updated[index].maxVisitedStep ?? updated[index].step.rawValue, updated[index].step.rawValue)
        guard persist(updated) else { return false }
        stories = updated
        return true
    }

    @discardableResult
    func enqueue(_ job: GenerationJob) -> Bool {
        guard !jobs.contains(where: { $0.id == job.id }) else { return true }
        jobs.append(job)
        guard persistState() else { jobs.removeAll { $0.id == job.id }; return false }
        return true
    }

    @discardableResult
    func removeJob(_ id: UUID) -> Bool {
        let old = jobs
        jobs.removeAll { $0.id == id }
        guard persistState() else { jobs = old; return false }
        return true
    }

    @discardableResult
    func resumeJob(_ id: UUID, startAttempt: Bool = true) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        let original = jobs
        jobs[index].errorMessage = nil
        jobs[index].resumeRemoteResponse = nil
        if startAttempt { jobs[index].attemptStartedAt = Date() }
        jobs[index].suspendedAt = nil
        guard persistState() else { jobs = original; return false }
        return true
    }

    @discardableResult
    func suspendJobs(_ ids: Set<UUID>, at date: Date = Date()) -> Bool {
        let original = jobs
        for index in jobs.indices where ids.contains(jobs[index].id) && jobs[index].errorMessage == nil {
            jobs[index].suspendedAt = jobs[index].suspendedAt ?? date
        }
        guard persistState() else { jobs = original; return false }
        return true
    }

    func setJobError(_ id: UUID, _ message: String?, resumeRemoteResponse: Bool? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let original = jobs
        jobs[index].errorMessage = message
        jobs[index].resumeRemoteResponse = resumeRemoteResponse
        if !persistState() { jobs = original }
    }

    func setIllustrationPhase(_ id: UUID, _ phase: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].illustrationPhase != phase else { return }
        jobs[index].illustrationPhase = phase
        _ = persistState()
    }

    @discardableResult
    private func persistState() -> Bool {
        let state = StorySavedState(activeID: activeID, castDraft: castDraft, draftID: draftID, jobs: jobs, castPhotoDraftFilename: castPhotoDraftFilename)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            storageError = nil
            return true
        } catch { storageError = "Не удалось сохранить изменения на iPhone. Проверьте свободное место."; return false }
    }

    func image(for session: StorySession, stage: ImageStage) -> UIImage? {
        guard let name = session.imageFiles[stage.rawValue] else { return nil }
        return UIImage(contentsOfFile: imageDirectory.appendingPathComponent(name).path)
    }

    func imageReferences(for session: StorySession, direction: StoryArtDirection) throws -> [StoryImageReference] {
        var filenames = Set<String>()
        return try direction.visibleCharacterIDs.compactMap { id in
            guard let reference = session.characterReferences?[id], filenames.insert(reference.filename).inserted else { return nil }
            guard reference.filename == URL(fileURLWithPath: reference.filename).lastPathComponent else { throw StoryPersistenceError.save }
            let bytes = try Data(contentsOf: imageDirectory.appendingPathComponent(reference.filename))
            return StoryImageReference(filename: "cast-reference-\(filenames.count).jpg", characterIDs: reference.characterIDs, bytes: bytes)
        }
    }

    func saveImage(_ data: Data, stage: ImageStage, sessionID: UUID, verifiedDirection: StoryArtDirection? = nil) throws {
        guard let index = stories.firstIndex(where: { $0.id == sessionID }) else { return }
        let filename = "\(sessionID.uuidString)-\(stage.rawValue)-\(UUID().uuidString).jpg"
        let destination = imageDirectory.appendingPathComponent(filename)
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var updated = stories
        let oldFilename = updated[index].imageFiles[stage.rawValue]
        updated[index].imageFiles[stage.rawValue] = filename
        var referenceFile: URL?
        if let direction = verifiedDirection {
            guard let merged = StoryArtRules.merged(direction, with: updated[index].characterPassports ?? [], initialCast: updated[index].plan.castRoster ?? []) else {
                try? FileManager.default.removeItem(at: destination)
                throw StoryPersistenceError.save
            }
            updated[index].characterPassports = merged
            if direction.visibleCharacterIDs.contains(where: { updated[index].characterReferences?[$0] == nil }) {
                let name = "\(sessionID.uuidString)-reference-\(UUID().uuidString).jpg"
                let file = imageDirectory.appendingPathComponent(name)
                do { try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
                catch { try? FileManager.default.removeItem(at: destination); throw error }
                referenceFile = file
                var references = updated[index].characterReferences ?? [:]
                let reference = StoryCharacterReference(filename: name, characterIDs: direction.visibleCharacterIDs)
                for id in direction.visibleCharacterIDs where references[id] == nil { references[id] = reference }
                updated[index].characterReferences = references
            }
        }
        guard persist(updated) else {
            try? FileManager.default.removeItem(at: destination)
            if let referenceFile { try? FileManager.default.removeItem(at: referenceFile) }
            throw StoryPersistenceError.save
        }
        stories = updated
        if let oldFilename { try? FileManager.default.removeItem(at: imageDirectory.appendingPathComponent(oldFilename)) }
    }

    func invalidate(_ stages: [ImageStage], clearMiddle: Bool = false, clearEnding: Bool = false) {
        guard let id = activeID else { return }
        var obsolete: [String] = []
        let saved = updateStory(id) { story in
            story.maxVisitedStep = story.step.rawValue
            for stage in stages {
                if let filename = story.imageFiles.removeValue(forKey: stage.rawValue) { obsolete.append(filename) }
                story.artDirections?.removeValue(forKey: stage.rawValue)
            }
            if clearMiddle { story.middleNarration = "" }
            if clearEnding {
                story.endingNarration = ""
                story.completedAt = nil
            }
        }
        if saved {
            for filename in obsolete { try? FileManager.default.removeItem(at: imageDirectory.appendingPathComponent(filename)) }
        }
    }

    private func persist(_ value: [StorySession]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: libraryURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            storageError = nil
            return true
        } catch { storageError = "Не удалось сохранить историю на iPhone. Проверьте свободное место."; return false }
    }
}
