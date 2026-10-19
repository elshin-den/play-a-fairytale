import AVFoundation
import SwiftUI

@main
struct PlayFairytaleApp: App {
    @UIApplicationDelegateAdaptor(StoryAppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup {
            AdventureView()
                .preferredColorScheme(.light)
        }
    }
}

private enum Theme {
    static let cream = Color(red: 1, green: 0.966, blue: 0.91)
    static let paper = Color(red: 1, green: 0.994, blue: 0.977)
    static let ink = Color(red: 0.16, green: 0.20, blue: 0.28)
    static let quiet = Color(red: 0.42, green: 0.44, blue: 0.47)
    static let fox = Color(red: 0.91, green: 0.42, blue: 0.28)
    static let teal = Color(red: 0.21, green: 0.44, blue: 0.44)
    static let gold = Color(red: 1, green: 0.78, blue: 0.37)
}

private final class StoryVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var speaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(_ text: String) {
        if synthesizer.isSpeaking {
            stop()
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        utterance.rate = 0.46
        synthesizer.speak(utterance)
        speaking = true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.speaking = false }
    }
}

struct AdventureView: View {
    @StateObject private var store = StoryStore.shared
    @StateObject private var generation = StoryGeneration.shared
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var voice = StoryVoice()
    @State private var voiceBusy = false
    @State private var castPhotoBusy = false
    @State private var showLibrary = false
    @State private var showKeySettings = false
    @State private var hasKey = PersonalKeyStore.load() != nil
    private var busyMessage: String? { generation.busyMessage }
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Theme.cream.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    generationErrors
                    if let story = store.active {
                        stageNavigator(story)
                        if story.castPhotoFilename != nil && story.plan.castRoster == nil {
                            freshStoryCard(story)
                        }
                        storyContent(story)
                    } else {
                        homeContent
                    }
                }
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            if let job = generation.busyJob {
                Color.black.opacity(0.34).ignoresSafeArea()
                GenerationWaitingCard(job: job) {
                    generation.cancel(job)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let story = store.active {
                bottomAction(for: story)
            }
        }
        .task {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["FAIRYTALE_STORY_PREVIEW"] == "1" {
                for job in store.jobs { _ = store.removeJob(job.id) }
                let fixture = #"{"title":"Звёздочка для лесного маяка","introduction":"Вечером лисёнок заметил на ковре золотую звёздочку. Она тихо позванивала, словно маленький колокольчик. За окном уже темнело, а на лесной тропинке погас маяк. Лисёнок поднял звёздочку на ладони и сказал: «Поможем путникам найти дорогу домой!» До леса можно было добраться по мосту или через сад. Какой путь выберем вместе?","parentHint":"Спросите ребёнка, кому сегодня поможет герой. Предложите придумать свой путь.","openingScene":"An original cartoon fox discovers a small golden star in a cozy room.","dynamicActivities":true,"visualCharacter":"A small original orange fox with white cheeks and a fluffy tail."}"#
                if let plan = try? JSONDecoder().decode(StoryPlan.self, from: Data(fixture.utf8)) {
                    _ = store.start(plan, mascotStory: true, initialIdea: "Демонстрационная сказка с вымышленным лисёнком")
                    if let id = store.activeID, let bytes = UIImage(named: "Mascot")?.jpegData(compressionQuality: 0.9) {
                        try? store.saveImage(bytes, stage: .opening, sessionID: id)
                    }
                }
                return
            }
            if ProcessInfo.processInfo.environment["LIS_WAITING_PREVIEW"] == "1" {
                store.goHome()
                for job in store.jobs { _ = store.removeJob(job.id) }
                _ = store.enqueue(GenerationJob(kind: .newStory, idea: "Симулятор: проверка игр ожидания"))
                return
            }
            #endif
            generation.resumeAfterBackground()
            await StoryAI.cleanupRemoteResponses()
        }
        .onChange(of: scenePhase) { _, phase in
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["LIS_WAITING_PREVIEW"] == "1" || ProcessInfo.processInfo.environment["FAIRYTALE_STORY_PREVIEW"] == "1" { return }
            #endif
            if phase == .background { generation.suspend() }
            if phase == .active {
                generation.resumeAfterBackground()
                Task { await StoryAI.cleanupRemoteResponses() }
            }
        }
        .sheet(isPresented: $showLibrary) { librarySheet }
        .sheet(isPresented: $showKeySettings) {
            KeySettingsView {
                hasKey = PersonalKeyStore.load() != nil
            }
        }
        .alert("Не получилось", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Понятно", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if store.active != nil {
                Button {
                    voice.stop()
                    goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44)
                        .background(Theme.paper, in: Circle())
                }
                .accessibilityLabel("Назад к предыдущему этапу")
                .disabled(voiceBusy)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("ИГРАЙ В СКАЗКУ")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .tracking(1.8)
                    .foregroundStyle(Theme.teal)
                if let story = store.active {
                    Text(story.title)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let story = store.active {
                Button { voice.toggle(spokenText(for: story)) } label: {
                    Image(systemName: voice.speaking ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44)
                        .background(Theme.paper, in: Circle())
                }
                .accessibilityLabel(voice.speaking ? "Остановить чтение" : "Прочитать вслух")
                .disabled(voiceBusy)
            } else {
                Button { showKeySettings = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 19))
                        .frame(width: 44, height: 44)
                        .background(Theme.paper, in: Circle())
                }
                .accessibilityLabel("Настройки ключа OpenAI")
            }
        }
        .foregroundStyle(Theme.ink)
    }

    private func stageNavigator(_ story: StorySession) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(StoryStep.allCases.filter { $0.rawValue <= max(story.maxVisitedStep ?? story.step.rawValue, story.step.rawValue) }, id: \.rawValue) { step in
                    if step != .found || story.usesDynamicActivities || !(story.plan.foundScene ?? "").isEmpty {
                        Button {
                            voice.stop()
                            store.updateActive { $0.step = step }
                        } label: {
                            Text(stepLabel(step))
                                .font(.system(size: 14, weight: step == story.step ? .bold : .medium, design: .rounded))
                                .foregroundStyle(step == story.step ? .white : Theme.teal)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 9)
                                .background(step == story.step ? Theme.teal : Theme.paper, in: Capsule())
                        }
                        .disabled(step == story.step || voiceBusy)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func stepLabel(_ step: StoryStep) -> String {
        switch step {
        case .opening: return "Начало"
        case .find: return "Первый путь"
        case .found: return "Новый поворот"
        case .build: return "Действие"
        case .reveal: return "Продолжение"
        case .act: return "Игра"
        case .ending: return "Финал"
        }
    }

    private var homeContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image("Mascot")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
                .frame(height: 260)
                .accessibilityLabel("Лисёнок с золотой звездой")
            heading("Сказка начинается")
            Text("Приключение для ребёнка и родителя")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.teal)
            bodyText("Расскажите, кто отправится в приключение. Встречайте сказочных жителей, выбирайте путь и помогайте героям вместе.")
            if let unfinished = store.stories.first(where: { !$0.isComplete }) {
                Button {
                    store.open(unfinished.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("ПРОДОЛЖИТЬ")
                                .font(.system(size: 12, weight: .heavy, design: .rounded))
                                .tracking(1.4)
                            Text(unfinished.title)
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                        }
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .foregroundStyle(Theme.teal)
                    .padding(18)
                    .background(Theme.paper, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            VoiceAnswerView(
                title: "Кого пригласим в сказку?",
                placeholder: "Назовите любимых героев и расскажите, чего хочется. Если добавите фото, поясните, кто где: «Слева взрослый, рядом ребёнок. Мы идём спасать маленького дракона».",
                text: $store.castDraft,
                contextID: "cast-" + store.draftID.uuidString,
                transcriptionContext: "Новая сказка. Вопрос семье: «Кого пригласим в сказку?» Родитель или ребёнок называет участников, персонажей мультфильмов и рассказывает свои пожелания. Может объяснять, кто слева или справа на общем фото и кем хочет быть в сказке. Это новая команда; персонажи прошлых историй здесь не подразумеваются.",
                beforeRecording: { voice.stop() },
                onBusyChanged: { voiceBusy = $0 }
            )
            .disabled(castPhotoBusy)
            StoryPhotoInput(
                contextID: "cast-photo-" + store.draftID.uuidString,
                photoFilename: Binding(
                    get: { store.castPhotoDraftFilename },
                    set: { filename in
                        if !store.setCastPhotoDraft(filename) {
                            errorMessage = store.storageError ?? "Не удалось сохранить фото участников. Попробуйте ещё раз."
                        }
                    }
                ),
                purpose: .cast,
                onBusyChanged: { castPhotoBusy = $0 }
            )
            .disabled(voiceBusy)
            .padding(16)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 20))
            .accessibilityIdentifier("castPhotoInput")
            if voiceBusy {
                Label("Закончите запись и дождитесь полного текста — затем можно начинать сказку.", systemImage: "waveform")
                    .font(.subheadline)
                    .foregroundStyle(Theme.teal)
                    .fixedSize(horizontal: false, vertical: true)
            } else if castPhotoBusy {
                Label("Дождитесь сохранения фото — оно появится в вашей сказке.", systemImage: "photo")
                    .font(.subheadline)
                    .foregroundStyle(Theme.teal)
                    .fixedSize(horizontal: false, vertical: true)
            } else if generation.failures.contains(where: { $0.kind == .newStory }) {
                Text("Предыдущая попытка не удалась. Можно исправить рассказ или заменить фото выше и начать заново.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: startNew) {
                HStack {
                    Text("Начать новую историю")
                    Spacer()
                    Image(systemName: "sparkles")
                }
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(20)
                .background(Theme.fox, in: RoundedRectangle(cornerRadius: 20))
            }
            .accessibilityIdentifier("newStory")
            .accessibilityHint(voiceBusy ? "Сначала закончите запись и дождитесь полного текста" : "Создать сказку по вашему рассказу и фото участников")
            .disabled(busyMessage != nil)
            Button { showLibrary = true } label: {
                Label("Наши истории · \(store.stories.count)", systemImage: "books.vertical.fill")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.teal)
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .background(Theme.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
            }
            Text("Для новой истории создаются семь рисунков — по одному на каждую карточку. Они сохраняются на этом iPhone. Генерация расходует средства вашего API-аккаунта.")
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func storyContent(_ story: StorySession) -> some View {
        switch story.step {
        case .opening:
            VStack(alignment: .leading, spacing: 18) {
                sceneImage(story, stage: .opening)
                eyebrow("НАЧАЛО ИСТОРИИ")
                heading(story.title)
                if let cast = story.plan.castRoster, !cast.isEmpty {
                    Text("Герои: " + cast.map(\.name).joined(separator: ", "))
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.teal)
                }
                bodyText(story.plan.introduction)
                if let first = story.plan.routeA, let second = story.plan.routeB {
                    choiceCard("Куда пойдём?", choices: [first.label, second.label], selected: story.routeIndex) { index in
                        chooseRoute(index, for: story)
                    }
                }
                parentNote(story.plan.parentHint)
            }
        case .find:
            sceneImage(story, stage: .search)
            if !story.findNarrationText.isEmpty { bodyText(story.findNarrationText) }
            activityCard(number: "01", title: "Исследуйте", symbol: "magnifyingglass", text: story.findTaskText)
            answerInput("Что вы сделали, узнали или нашли?", placeholder: "Расскажите всё: кого встретили, что решили и что нашли", text: field(\.foundItems, invalidate: [.found, .build, .middle, .play, .ending], clearDiscovery: true, clearBuildBeat: true, clearMiddle: true, clearEnding: true), for: story)
            photoInput(for: story, finding: true)
            parentNote("Проверьте полный текст ответа перед продолжением. Фото поможет сказке увидеть вашу находку.")
        case .found:
            VStack(alignment: .leading, spacing: 18) {
                sceneImage(story, stage: .found)
                eyebrow("ВАШ ХОД В СКАЗКЕ")
                heading("Посмотрите, что изменилось")
                if !story.foundNarrationText.isEmpty { bodyText(story.foundNarrationText) }
                if !story.foundItems.isEmpty { memoryLine("Вы рассказали", story.foundItems) }
            }
        case .build:
            sceneImage(story, stage: .build)
            if !story.buildNarrationText.isEmpty { bodyText(story.buildNarrationText) }
            activityCard(number: "02", title: "Помогите героям", symbol: "square.stack.3d.up.fill", text: story.buildTaskText)
            answerInput("Что у вас получилось?", placeholder: "Расскажите про поступок, разговор или постройку и все важные детали", text: field(\.construction, invalidate: [.middle, .play, .ending], clearBuildBeat: true, clearMiddle: true, clearEnding: true), for: story)
            photoInput(for: story, finding: false)
            parentNote("Можно сфотографировать результат и рассказать, что произошло. Сказка учтёт и фото, и ваш ответ.")
        case .reveal:
            VStack(alignment: .leading, spacing: 18) {
                sceneImage(story, stage: .middle)
                eyebrow("ИСТОРИЯ ПРОДОЛЖАЕТСЯ")
                heading("Что получилось у героя")
                bodyText(story.middleNarration.isEmpty ? "Продолжение сказки ещё пишется." : story.middleNarration)
                if story.middleNarration.isEmpty {
                    Button("Повторить продолжение") { makeMiddle(for: story) }
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.teal)
                        .disabled(busyMessage != nil)
                }
                parentNote("Вспомните, какое ваше решение помогло героям. Что они будут делать дальше?")
            }
        case .act:
            sceneImage(story, stage: .play)
            if !story.playNarrationText.isEmpty { bodyText(story.playNarrationText) }
            activityCard(number: "03", title: "Разыграйте", symbol: "theatermasks.fill", text: story.playTaskText)
            if let beat = story.buildBeat {
                choiceCard("Как поступит герой?", choices: [beat.choiceA, beat.choiceB], selected: story.endingChoiceIndex) { index in
                    chooseEnding(index, for: story)
                }
            }
            parentNote("Родитель тоже играет роль. Можно говорить за героя, а потом поменяться с ребёнком.")
            answerInput("Что вы сделали и сказали?", placeholder: "Выберите вариант выше или расскажите свой финал", text: finalResponseField(), for: story)
        case .ending:
            VStack(alignment: .leading, spacing: 18) {
                sceneImage(story, stage: .ending)
                eyebrow("ВАШ ФИНАЛ")
                heading(story.title)
                bodyText(story.endingNarration.isEmpty ? "Финал ещё пишется." : story.endingNarration)
                if story.endingNarration.isEmpty {
                    Button("Повторить финал") { makeEnding(for: story) }
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.teal)
                        .disabled(busyMessage != nil)
                }
                memoryCard(story)
                if let facts = story.endingFacts, !facts.isEmpty {
                    DisclosureGroup("Какие детали запомнила сказка") {
                        ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                            Text("• " + fact).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                        }
                    }
                    .font(.subheadline)
                }
                Button("Сыграть эту историю снова") { store.replay(story) }
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.teal)
                    .padding(.top, 6)
            }
        }
    }

    private func freshStoryCard(_ story: StorySession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("В сказке появились лишние участники?")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.ink)
            Text("Создайте новую по тому же рассказу и фото. Эта история останется в библиотеке.")
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
            Button {
                voice.stop()
                hasKey = PersonalKeyStore.load() != nil
                guard hasKey else { showKeySettings = true; return }
                showStartResult(generation.start(idea: story.initialIdea ?? "", castPhotoFilename: story.castPhotoFilename))
            } label: {
                Label("Новая сказка с этими героями", systemImage: "book.closed.fill")
            }
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.teal)
            .disabled(voiceBusy || busyMessage != nil)
            .accessibilityIdentifier("newStoryWithSameCast")
            Text("Создание новой сказки и рисунков оплачивается через ваш API.")
                .font(.caption)
                .foregroundStyle(Theme.quiet)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 18))
    }

    private func sceneImage(_ story: StorySession, stage: ImageStage) -> some View {
        Group {
            if let art = store.image(for: story, stage: stage) {
                VStack(alignment: .leading, spacing: 10) {
                    Image(uiImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Иллюстрация к истории \(story.title)")
                    if generation.isImagePending(stage, story: story) {
                        HStack {
                            ProgressView()
                            Text(generation.imageMessage(stage, story: story))
                            Spacer()
                            Button("Отменить") {
                                for job in store.jobs where job.kind == .image && job.imageStage == stage && job.matches(story) && job.errorMessage == nil {
                                    generation.cancel(job)
                                }
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(Theme.teal)
                        WaitingPlayCard(seed: stage.rawValue.utf8.reduce(0) { $0 + Int($1) })
                    } else {
                        Button {
                            voice.stop()
                            if case .failed(let message) = generation.redrawImage(stage, story: story) {
                                errorMessage = message
                            }
                        } label: {
                            Label("Перерисовать в мультстиле", systemImage: "paintbrush.pointed.fill")
                        }
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.teal)
                        .disabled(voiceBusy || busyMessage != nil)
                        .accessibilityIdentifier("redrawCartoonImage")
                        Text("Новая картинка заменит эту после готовности. Повторная генерация оплачивается через ваш API.")
                            .font(.caption)
                            .foregroundStyle(Theme.quiet)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(Theme.gold)
                    Text(generation.isImagePending(stage, story: story) ? generation.imageMessage(stage, story: story) : "Рисунок ещё не готов")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.quiet)
                    if generation.isImagePending(stage, story: story) {
                        WaitingPlayCard(seed: stage.rawValue.utf8.reduce(0) { $0 + Int($1) })
                    }
                    if !generation.isImagePending(stage, story: story) && busyMessage == nil {
                        Button("Нарисовать") { generateImage(stage, for: story) }
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.teal)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 260)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }

    private func bottomAction(for story: StorySession) -> some View {
        Button { advance(story) } label: {
            HStack {
                Text(actionTitle(for: story.step))
                Spacer()
                Image(systemName: "arrow.right")
            }
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(height: 58)
            .background(Theme.fox, in: RoundedRectangle(cornerRadius: 20))
        }
        .accessibilityIdentifier("mainAction")
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(Theme.cream.opacity(0.98))
        .disabled(busyMessage != nil || voiceBusy
                  || (story.step == .reveal && story.middleNarration.isEmpty)
                  || (story.step == .opening && story.usesDynamicActivities && story.routeIndex == nil))
    }

    private func actionTitle(for step: StoryStep) -> String {
        switch step {
        case .opening: return "Отправиться в путь"
        case .find: return "Наш ответ — дальше"
        case .found: return "Что будем делать?"
        case .build: return "Готово — продолжить"
        case .reveal: return "Навстречу приключению"
        case .act: return "Создать финал"
        case .ending: return "К нашим историям"
        }
    }

    private func advance(_ story: StorySession) {
        voice.stop()
        switch story.step {
        case .opening:
            store.updateActive { $0.step = .find }
            if let updated = store.active { generateImage(.search, for: updated) }
        case .find:
            if story.usesDynamicActivities {
                guard !story.foundItems.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || story.foundPhotoFilename != nil else {
                    errorMessage = "Расскажите, что произошло, или добавьте фото, чтобы продолжить вашу сказку."
                    return
                }
                if story.discoveryBeat != nil {
                    store.updateActive { $0.step = .found }
                    if let updated = store.active { generateImage(.found, for: updated) }
                } else {
                    makeDiscovery(for: story)
                }
            } else if (story.plan.foundScene ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.updateActive { $0.step = .build }
                if let updated = store.active { generateImage(.build, for: updated) }
            } else {
                store.updateActive { $0.step = .found }
                if let updated = store.active { generateImage(.found, for: updated) }
            }
        case .found:
            store.updateActive { $0.step = .build }
            if let updated = store.active { generateImage(.build, for: updated) }
        case .build:
            if story.usesDynamicActivities {
                guard !story.construction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || story.constructionPhotoFilename != nil else {
                    errorMessage = "Расскажите, что у вас получилось, или добавьте фото результата."
                    return
                }
                if story.buildBeat != nil {
                    store.updateActive { $0.step = .reveal }
                    if let updated = store.active { generateImage(.middle, for: updated) }
                } else {
                    makeBuildBeat(for: story)
                }
            } else {
                store.updateActive { $0.step = .reveal }
                if let updated = store.active { makeMiddle(for: updated) }
            }
        case .reveal:
            store.updateActive { $0.step = .act }
            if let updated = store.active { generateImage(.play, for: updated) }
        case .act:
            if story.usesDynamicActivities && story.endingChoiceIndex == nil
                && (story.finalResponse ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errorMessage = "Выберите поступок героя или расскажите свой вариант голосом."
                return
            }
            store.updateActive { $0.step = .ending }
            if let updated = store.active { makeEnding(for: updated) }
        case .ending:
            store.goHome()
        }
    }

    private func goBack() {
        guard let story = store.active else { return }
        voice.stop()
        let previous: StoryStep?
        switch story.step {
        case .opening: previous = nil
        case .find: previous = .opening
        case .found: previous = .find
        case .build: previous = (story.plan.foundScene ?? "").isEmpty && !story.usesDynamicActivities ? .find : .found
        case .reveal: previous = .build
        case .act: previous = .reveal
        case .ending: previous = .act
        }
        if let previous { store.updateActive { $0.step = previous } }
        else { store.goHome() }
    }

    private func startNew() {
        guard !voiceBusy else {
            errorMessage = "Сначала закончите запись и дождитесь расшифровки. Проверьте полный текст ответа — после этого можно начинать сказку."
            return
        }
        guard !castPhotoBusy else {
            errorMessage = "Дождитесь сохранения фото участников, затем начинайте сказку."
            return
        }
        hasKey = PersonalKeyStore.load() != nil
        guard hasKey else { showKeySettings = true; return }
        let idea = store.castDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty || store.castPhotoDraftFilename != nil else {
            errorMessage = "Расскажите, кого пригласить в сказку, или добавьте фото участников."
            return
        }
        showStartResult(generation.start(idea: idea, castPhotoFilename: store.castPhotoDraftFilename))
    }

    private func showStartResult(_ result: StoryGeneration.StartResult) {
        switch result {
        case .started: break
        case .alreadyRunning:
            errorMessage = "Сказка уже создаётся. Дождитесь результата или отмените текущую генерацию, чтобы начать другую."
        case .failed(let message):
            errorMessage = message
        }
    }

    private func chooseRoute(_ index: Int, for story: StorySession) {
        guard story.routeIndex != index else { return }
        store.updateActive {
            $0.routeIndex = index
            $0.foundItems = ""
            $0.foundPhotoFilename = nil
            $0.constructionPhotoFilename = nil
            $0.construction = ""
            $0.finalResponse = nil
            $0.endingChoiceIndex = nil
            $0.discoveryBeat = nil
            $0.buildBeat = nil
            $0.middleNarration = ""
            $0.endingNarration = ""
        }
        store.invalidate([.search, .found, .build, .middle, .play, .ending], clearMiddle: true, clearEnding: true)
    }

    private func chooseEnding(_ index: Int, for story: StorySession) {
        guard story.endingChoiceIndex != index else { return }
        store.updateActive {
            $0.endingChoiceIndex = index
            $0.finalResponse = nil
            $0.finalSceneOverride = nil
        }
        store.invalidate([.ending], clearEnding: true)
    }

    private func makeDiscovery(for story: StorySession) { generation.enqueue(.discovery, story: story) }
    private func makeBuildBeat(for story: StorySession) { generation.enqueue(.build, story: story) }
    private func generateImage(_ stage: ImageStage, for story: StorySession) { generation.image(stage, story: story) }
    private func makeMiddle(for story: StorySession) {
        if story.middleNarration.isEmpty { generation.enqueue(.middle, story: story) }
        else { generateImage(.middle, for: story) }
    }
    private func makeEnding(for story: StorySession) {
        if story.endingNarration.isEmpty { generation.enqueue(.ending, story: story) }
        else { generateImage(.ending, for: story) }
    }

    private func field(_ path: WritableKeyPath<StorySession, String>, invalidate stages: [ImageStage], clearDiscovery: Bool = false, clearBuildBeat: Bool = false, clearMiddle: Bool = false, clearEnding: Bool = false) -> Binding<String> {
        let storyID = store.activeID
        let route = store.active?.routeIndex
        return Binding(
            get: { store.active?[keyPath: path] ?? "" },
            set: { value in
                guard store.activeID == storyID, store.active?.routeIndex == route,
                      store.active?[keyPath: path] != value else { return }
                store.updateActive {
                    $0[keyPath: path] = value
                    if clearDiscovery { $0.discoveryBeat = nil }
                    if clearBuildBeat { $0.buildBeat = nil }
                    if clearEnding { $0.finalSceneOverride = nil; $0.endingFacts = nil }
                }
                store.invalidate(stages, clearMiddle: clearMiddle, clearEnding: clearEnding)
            }
        )
    }

    private func finalResponseField() -> Binding<String> {
        let storyID = store.activeID
        let route = store.active?.routeIndex
        return Binding(
            get: { store.active?.finalResponse ?? "" },
            set: { value in
                guard store.activeID == storyID, store.active?.routeIndex == route,
                      store.active?.finalResponse != value else { return }
                store.updateActive {
                    $0.finalResponse = value
                    $0.finalSceneOverride = nil
                }
                store.invalidate([.ending], clearEnding: true)
            }
        )
    }

    private func spokenText(for story: StorySession) -> String {
        switch story.step {
        case .opening: return story.plan.introduction
        case .find: return [story.findNarrationText, story.findTaskText].joined(separator: " ")
        case .found: return story.foundNarrationText
        case .build: return [story.buildNarrationText, story.buildTaskText].joined(separator: " ")
        case .reveal: return story.middleNarration
        case .act: return [story.playNarrationText, story.playTaskText].joined(separator: " ")
        case .ending: return story.endingNarration
        }
    }

    private var librarySheet: some View {
        NavigationStack {
            List {
                if store.stories.isEmpty {
                    Text("Здесь появятся ваши приключения.")
                        .foregroundStyle(Theme.quiet)
                }
                ForEach(store.stories) { story in
                    Button {
                        store.open(story.id)
                        showLibrary = false
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(story.title)
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.ink)
                            Text(story.isComplete ? "Готовая история" : "Можно продолжить")
                                .font(.system(size: 13, design: .rounded))
                                .foregroundStyle(Theme.teal)
                            Text(story.startedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 12, design: .rounded))
                                .foregroundStyle(Theme.quiet)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Наши истории")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { showLibrary = false }
                }
            }
        }
    }

    private func memoryCard(_ story: StorySession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Как это было у вас")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
            if let route = story.activeRoute { memoryLine("Выбрали путь", route.label) }
            memoryLine("Первый ход", story.foundItems)
            memoryLine("Сделали", story.construction)
            if !story.endingChoiceText.isEmpty { memoryLine("Выбрали поступок", story.endingChoiceText) }
            if let answer = story.finalResponse, !answer.isEmpty {
                memoryLine("Рассказали", answer)
            } else {
                memoryLine("Сказали", story.childLine)
                memoryLine("Придумали финал", story.endingIdea)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 20))
    }

    private func memoryLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label + ":").fontWeight(.bold)
            Text(value.isEmpty ? "свою версию" : value)
        }
        .font(.system(size: 15, design: .rounded))
        .foregroundStyle(Theme.quiet)
    }

    private func answerInput(_ title: String, placeholder: String, text: Binding<String>, for story: StorySession) -> some View {
        VoiceAnswerView(title: title, placeholder: placeholder, text: text,
                        contextID: "\(story.id.uuidString)-\(story.routeIndex ?? -1)-\(story.step.rawValue)",
                        transcriptionContext: transcriptionContext(for: story, question: title),
                        beforeRecording: { voice.stop() }, onBusyChanged: { voiceBusy = $0 })
    }

    private func transcriptionContext(for story: StorySession, question: String) -> String {
        let scene: String
        switch story.step {
        case .find: scene = story.findNarrationText
        case .build: scene = story.buildNarrationText
        case .act: scene = story.playNarrationText
        default: scene = story.plan.introduction
        }
        return String("Вопрос семье: \(question)\nУчастники и первоначальный замысел: \(story.initialIdea ?? "")\nУже прочитанная сцена: \(scene)".prefix(1500))
    }

    private func photoInput(for story: StorySession, finding: Bool) -> some View {
        StoryPhotoInput(contextID: "\(story.id.uuidString)-\(story.routeIndex ?? -1)-\(story.step.rawValue)", photoFilename: Binding(
            get: { finding ? store.active?.foundPhotoFilename : store.active?.constructionPhotoFilename },
            set: { filename in
                guard store.activeID == story.id, store.active?.routeIndex == story.routeIndex else { return }
                store.updateActive {
                    if finding {
                        $0.foundPhotoFilename = filename
                        $0.discoveryBeat = nil
                    } else { $0.constructionPhotoFilename = filename }
                    $0.buildBeat = nil
                    $0.finalSceneOverride = nil
                    $0.endingFacts = nil
                }
                store.invalidate(finding ? [.found, .build, .middle, .play, .ending] : [.middle, .play, .ending], clearMiddle: true, clearEnding: true)
            }
        ))
    }

    private var generationErrors: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = store.storageError { Text(message).foregroundStyle(.red) }
            ForEach(generation.failures) { job in
                VStack(alignment: .leading, spacing: 10) {
                    Text(job.snapshot?.title ?? "Новая сказка").font(.headline)
                    Text(job.errorMessage ?? "Не удалось продолжить").font(.subheadline)
                    HStack {
                        Button(generation.canResumeRemote(job) ? "Проверить готовую сказку" : "Повторить") { showStartResult(generation.retry(job)) }
                        Spacer()
                        Button("Отменить") { generation.cancel(job) }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(16)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private func choiceCard(_ title: String, choices: [String], selected: Int?, onChoose: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
            ForEach(choices.indices, id: \.self) { index in
                Button { onChoose(index) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected == index ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                        Text(choices[index])
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                    .padding(15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(selected == index ? Theme.gold.opacity(0.3) : Theme.cream, in: RoundedRectangle(cornerRadius: 15))
                }
                .accessibilityAddTraits(selected == index ? [.isSelected] : [])
                .disabled(voiceBusy)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 21))
    }

    private func activityCard(number: String, title: String, symbol: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(Theme.teal, in: RoundedRectangle(cornerRadius: 17))
                VStack(alignment: .leading, spacing: 3) {
                    eyebrow("КАРТОЧКА \(number)")
                    Text(title)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                }
            }
            bodyText(text)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 26))
        .padding(.top, 22)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 31, weight: .bold, design: .rounded))
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bodyText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 19, design: .rounded))
            .foregroundStyle(Theme.ink)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .heavy, design: .rounded))
            .tracking(1.6)
            .foregroundStyle(Theme.fox)
    }

    private func parentNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, design: .rounded))
            .foregroundStyle(Theme.quiet)
            .fixedSize(horizontal: false, vertical: true)
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.gold.opacity(0.19), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct WaitingPlayCard: View {
    let seed: Int
    @State private var offset = 0
    @StateObject private var voice = StoryVoice()
    private static let games: [(String, String)] = [
        ("Зеркало", "Взрослый медленно показывает смешное лицо, ребёнок повторяет. Потом поменяйтесь: теперь зеркало — взрослый!"),
        ("Тихие путешественники", "Вместе сделайте три самых тихих шага по полу. Взрослый превращается в сонного сторожа: услышит ли он ваши шаги? Потом поменяйтесь."),
        ("Угадай узор", "Нарисуйте пальцем на ладони друг друга круг, дорожку или солнышко. Попробуйте угадать узор с закрытыми глазами."),
        ("Разговор без слов", "Покажите друг другу без слов: «Я удивился!», «Мне смешно!» и «Пора спать». Взрослый угадывает, потом показывает сам."),
        ("Оркестр леса", "Взрослый тихо изображает ветер, ребёнок — шуршание листьев. По взмаху руки лес замирает. Теперь ребёнок дирижирует!"),
        ("Маленький и большой", "Покажите на месте, как шагает крошечный путешественник, а как важный великан. Взрослый повторяет вашу походку. Ноги остаются на полу."),
        ("Рисунок в воздухе", "Ребёнок рисует пальцем в воздухе простой узор, взрослый повторяет. Потом взрослый добавляет завиток — сможете повторить вместе?"),
        ("Передай искорку", "Представьте маленькую тёплую искорку в ладонях. Передайте её друг другу: сначала осторожно, потом с самой смешной улыбкой.")
    ]
    private var game: (String, String) { Self.games[(abs(seed % Self.games.count) + offset) % Self.games.count] }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Поиграем, пока ждём", systemImage: "hands.sparkles.fill")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.teal)
            Text(game.0).font(.system(size: 20, weight: .bold, design: .rounded))
            Text(game.1).font(.system(size: 16, design: .rounded)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("waitingActivityInstruction")
            HStack {
                Button { voice.toggle(game.0 + ". " + game.1) } label: {
                    Label(voice.speaking ? "Остановить" : "Послушать", systemImage: voice.speaking ? "stop.fill" : "speaker.wave.2")
                }
                Spacer()
                Button("Ещё игра") { voice.stop(); offset += 1 }
                    .accessibilityIdentifier("nextWaitingActivity")
            }
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .buttonStyle(.bordered)
        }
        .foregroundStyle(Theme.ink)
        .padding(16)
        .background(Theme.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
        .onDisappear { voice.stop() }
    }
}

private struct GenerationWaitingCard: View {
    let job: GenerationJob
    let cancel: () -> Void
    @State private var transfer: StoryTransferProgress?
    @State private var remote: StoryRemoteProgress?

    private var phaseText: String {
        if let remote {
            switch remote.phase {
            case "queued": return "OpenAI принял задание. Ожидаем начало…"
            case "in_progress": return "OpenAI пишет сказку…"
            case "completed": return "Сохраняем готовую сказку…"
            default: return "Получаем результат задания…"
            }
        }
        switch transfer?.phase {
        case .none, .queued: return "Подключаемся к сервису…"
        case .uploading: return "Отправляем ваш рассказ…"
        case .waitingForResponse: return "Рассказ отправлен. Ждём ответ…"
        case .receiving: return "Получаем готовую сказку…"
        case .completed: return "Сохраняем сказку…"
        case .failed: return "Запрос завершился. Проверяем результат…"
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let seconds = max(0, Int(timeline.date.timeIntervalSince(job.attemptStartedAt ?? job.createdAt)))
            ScrollView {
              VStack(spacing: 16) {
                ProgressView().tint(Theme.fox).scaleEffect(1.5)
                Text(job.message)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Text(phaseText)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                Text(String(format: "Прошло %d:%02d", seconds / 60, seconds % 60))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.quiet)
                    .accessibilityIdentifier("generationElapsed")
                if seconds >= 60 {
                    Text(remote == nil ? "Ответ задерживается. Можно подождать или отменить — ваш рассказ сохранён." : "Сказка готовится на сервере. Можно свернуть приложение и вернуться позже.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                } else if job.kind == .newStory {
                    Text("Сначала появится текст, затем рисунок.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                }
                Text("Можно свернуть приложение. Задание и ваши ответы сохранены.")
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                WaitingPlayCard(seed: job.id.uuidString.utf8.reduce(0) { $0 + Int($1) })
                Button("Отменить генерацию", action: cancel)
                    .font(.subheadline)
              }
              .padding(24)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 350, maxHeight: 680)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 25))
        }
        .task(id: job.id) {
            while !Task.isCancelled {
                let progress = await StoryBackgroundTransport.shared.progress(id: job.id.uuidString)
                let remoteProgress = await StoryResponsePolling.shared.progress(id: job.id.uuidString)
                guard !Task.isCancelled else { return }
                transfer = progress
                remote = remoteProgress
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }
}

private struct KeySettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var keyInput = ""
    @State private var hasKey = PersonalKeyStore.load() != nil
    @State private var errorMessage: String?
    let onChange: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Личный ключ OpenAI API") {
                    SecureField("sk-…", text: $keyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Сохранить ключ") {
                        do {
                            try PersonalKeyStore.save(keyInput)
                            keyInput = ""
                            hasKey = true
                            onChange()
                            dismiss()
                        } catch { errorMessage = error.localizedDescription }
                    }
                    .disabled(keyInput.isEmpty)
                    if hasKey {
                        Label("Ключ сохранён на этом iPhone", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(Theme.teal)
                        Button("Удалить ключ", role: .destructive) {
                            do {
                                try PersonalKeyStore.delete()
                                hasKey = false
                                onChange()
                            } catch { errorMessage = error.localizedDescription }
                        }
                    }
                }
                Section("Как это работает") {
                    Text("Ключ хранится в iOS Keychain с привязкой к этому устройству. Сказки и готовые рисунки сохраняются локально. При генерации приложение отправляет ваши слова и добавленные фото в OpenAI.")
                    Text("Чтобы сказка дождалась вас после закрытия приложения, ответ сохраняется у OpenAI. После получения и сохранения на iPhone приложение отправляет запрос удаления; при сбое повторяет его после возвращения. Если не вернуться в приложение, действует стандартный срок хранения OpenAI — 30 дней.")
                    Text("Текст: GPT‑6.1 Sol. Рисунки: GPT Image 2.5 Flare. За каждую генерацию списывается оплата с вашего API-аккаунта.")
                    Text("Для рисунков сохраняются паспорта и образцы героев. Модель проверяет количество героев и одежду и может один раз исправить рисунок. Готовая картинка показывается даже при оставшихся замечаниях; её можно перерисовать. Образцами становятся только прошедшие проверку картинки. Подготовка и проверки также расходуют средства API. Игры во время ожидания работают без запросов к модели.")
                }
            }
            .navigationTitle("Настройки")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .alert("Не получилось", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("Понятно", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}
