import AVFoundation
import CryptoKit
import SwiftUI

/// One recording answers all of the questions on a story card.
/// The parent owns the reviewed text; recordings and unfinished transcription are saved per context.
struct VoiceAnswerView: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let contextID: String
    var transcriptionContext: String = ""
    var beforeRecording: () -> Void = {}
    var onBusyChanged: (Bool) -> Void = { _ in }

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var audio = StoryAudioController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text("Ответьте на все вопросы одной записью. Можно сделать паузу и продолжить говорить.")
                .font(.subheadline).foregroundStyle(.secondary)

            if audio.isRecording {
                Button {
                    audio.finishRecording()
                } label: {
                    Label("Закончить запись · \(audio.elapsedDescription)", systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).tint(.red)
            } else if audio.isBusy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(audio.status).font(.subheadline)
                }
                Button("Продолжить позже") { audio.suspend() }
                    .font(.subheadline)
            } else {
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !audio.hasRecording {
                    recordButton("Записать ответ", mode: .replace, symbol: "mic.fill")
                        .buttonStyle(.borderedProminent)
                } else {
                    HStack {
                        recordButton("Перезаписать", mode: .replace, symbol: "arrow.counterclockwise")
                        recordButton("Дополнить", mode: .append, symbol: "mic.badge.plus")
                    }
                    .buttonStyle(.bordered)
                }
                if audio.hasPendingRecording {
                    Button {
                        beforeRecording()
                        audio.retryTranscription()
                    } label: {
                        Label("Продолжить распознавание", systemImage: "text.bubble")
                    }
                    .buttonStyle(.bordered)
                }
                if audio.hasAcceptedRecording && !audio.hasPendingRecording {
                    Button {
                        beforeRecording()
                        audio.retranscribeAccepted(acceptedText: text)
                    } label: {
                        Label("Распознать заново", systemImage: "arrow.clockwise.circle")
                    }
                    .buttonStyle(.bordered)
                    Text("Заново расшифруем сохранённый звук. Ручные правки текста будут заменены.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if audio.hasRecording {
                    Button {
                        beforeRecording()
                        audio.togglePlayback()
                    } label: {
                        Label(audio.isPlaying ? "Остановить прослушивание" : (audio.hasNewRecording ? "Послушать новую запись" : "Послушать ответ"),
                              systemImage: audio.isPlaying ? "stop.fill" : "play.fill")
                    }
                    .font(.subheadline)
                }
                if audio.hasNewRecording && audio.hasAcceptedRecording {
                    Button("Послушать предыдущий ответ") {
                        beforeRecording()
                        audio.togglePlayback(acceptedOnly: true)
                    }
                    .font(.subheadline)
                }
            }

            if !audio.status.isEmpty && !audio.isBusy {
                Text(audio.status).font(.caption).foregroundStyle(.secondary)
            }
            if let error = audio.errorMessage {
                Text(error).font(.subheadline).foregroundStyle(.red)
            }

            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 120, maxHeight: 230)
                    .disabled(audio.isBusy)
                    .accessibilityLabel("Полный ответ: можно проверить и исправить")
            }
            .padding(8)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12)))
            Text("Проверьте имена и детали в расшифровке перед продолжением. Текст можно исправить вручную.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Для распознавания запись отправляется в OpenAI через ваш API-ключ: около $0,0045 за минуту из баланса API.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { configure() }
        .onChange(of: contextID) { _, _ in configure() }
        .onChange(of: transcriptionContext) { _, _ in configure() }
        .onChange(of: audio.completedAnswer) { _, answer in
            guard let answer, answer.contextID == contextID else { return }
            guard text == answer.baseText else {
                audio.saveReviewedText(text, contextID: contextID)
                return
            }
            text = answer.text
        }
        .onChange(of: text) { _, value in audio.saveReviewedText(value, contextID: contextID) }
        .onChange(of: audio.isBusy) { _, busy in onBusyChanged(busy) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { audio.resumeIfNeeded() }
            else if phase == .background { audio.suspend(resumeWhenActive: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            audio.suspend()
        }
        .onDisappear {
            audio.suspend()
            onBusyChanged(false)
        }
    }

    private func recordButton(_ label: String, mode: StoryAudioController.RecordingMode, symbol: String) -> some View {
        Button {
            beforeRecording()
            audio.startRecording(mode: mode, acceptedText: text)
        } label: {
            Label(label, systemImage: symbol).frame(maxWidth: .infinity)
        }
    }

    private func configure() {
        audio.configure(contextID: contextID, transcriptionContext: transcriptionContext.isEmpty ? [title, placeholder].joined(separator: "\n") : transcriptionContext)
        // The story binding is authoritative, including an intentionally cleared answer.
        // Saved speech must never silently restore a discarded route or overwrite an edit.
        audio.saveReviewedText(text, contextID: contextID)
        onBusyChanged(audio.isBusy)
    }
}

@MainActor
private final class StoryAudioController: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    enum RecordingMode: String, Codable { case replace, append }
    struct CompletedAnswer: Equatable {
        let id = UUID()
        let contextID: String
        let baseText: String
        let text: String
    }
    private struct AudioPart: Codable {
        let filename: String
        let transcript: String
    }
    private struct PendingRecording: Codable {
        let filename: String
        let mode: RecordingMode
        let baseText: String
    }
    private struct TranscriptionPart: Codable {
        let filename: String
        var operationID: UUID
        var transcript: String?
        var failed: Bool?
    }
    private struct TranscriptionBatch: Codable {
        let id: UUID
        let mode: RecordingMode
        var baseText: String
        let context: String
        var parts: [TranscriptionPart]
    }
    private struct Archive: Codable {
        var text = ""
        var accepted: [AudioPart] = []
        var pending: PendingRecording?
        var transcription: TranscriptionBatch?
    }
    private enum AudioFailure: LocalizedError {
        case microphonePermission, empty, recording, missingFile, storage
        var errorDescription: String? {
            switch self {
            case .microphonePermission: return "Разрешите доступ к микрофону для «Играй в сказку» в настройках iPhone."
            case .empty: return "Не удалось расслышать ответ. Запись сохранена: послушайте её и попробуйте распознать снова."
            case .recording: return "Не удалось записать звук. Предыдущий ответ сохранён."
            case .missingFile: return "Не удалось прочитать запись. Предыдущий ответ сохранён; можно записать новый."
            case .storage: return "Не удалось сохранить расшифровку. Предыдущий ответ и запись сохранены; попробуйте ещё раз."
            }
        }
    }

    @Published private(set) var isRecording = false
    @Published private(set) var isPreparing = false
    @Published private(set) var isTranscribing = false
    @Published private(set) var isPlaying = false
    @Published private(set) var status = ""
    @Published private(set) var errorMessage: String?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var completedAnswer: CompletedAnswer?
    @Published private var archive = Archive()
    var isBusy: Bool { isRecording || isPreparing || isTranscribing }
    var hasPendingRecording: Bool { archive.pending != nil || archive.transcription != nil }
    var hasNewRecording: Bool { archive.pending != nil }
    var hasAcceptedRecording: Bool { !archive.accepted.isEmpty }
    var hasRecording: Bool { hasPendingRecording || hasAcceptedRecording }
    var elapsedDescription: String { String(format: "%d:%02d", Int(elapsed) / 60, Int(elapsed) % 60) }

    private var contextID = ""
    private var transcriptionContext = ""
    private var directory: URL?
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var playbackQueue: [URL] = []
    private var workflow: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var operationID = UUID()
    private var shouldResume = false
    private var ownsAudioSession = false

    func configure(contextID: String, transcriptionContext: String) {
        self.transcriptionContext = transcriptionContext
        guard self.contextID != contextID || directory == nil else { return }
        suspend()
        self.contextID = contextID
        completedAnswer = nil
        archive = Archive()
        errorMessage = nil
        status = ""
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let hash = SHA256.hash(data: Data(contextID.utf8)).map { String(format: "%02x", $0) }.joined()
            let directory = base.appendingPathComponent("VoiceAnswers", isDirectory: true).appendingPathComponent(hash, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            let manifest = directory.appendingPathComponent("answer.json")
            if FileManager.default.fileExists(atPath: manifest.path) {
                archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: manifest))
            }
            if hasPendingRecording { status = "Есть сохранённая запись. Её можно прослушать и распознать." }
        } catch {
            errorMessage = "Не удалось открыть сохранённый голосовой ответ. \(error.localizedDescription)"
        }
    }

    func saveReviewedText(_ text: String, contextID expectedContext: String) {
        guard contextID == expectedContext, archive.text != text else { return }
        // An external reset can arrive while recognition is running (for example, a route change).
        // Cancel that result before it can replace the new source-of-truth text.
        if isBusy { suspend() }
        archive.text = text
        if let pending = archive.pending {
            archive.pending = PendingRecording(filename: pending.filename, mode: pending.mode, baseText: text)
        }
        archive.transcription?.baseText = text
        persist()
    }

    func startRecording(mode: RecordingMode, acceptedText: String) {
        guard !isBusy, let directory else { return }
        stopPlayback()
        errorMessage = nil
        isPreparing = true
        status = "Подготавливаем микрофон…"
        let operation = UUID()
        operationID = operation
        workflow = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.requestPermissions()
                guard self.operationID == operation, !Task.isCancelled else { return }
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
                self.ownsAudioSession = true
                let filename = "answer-\(UUID().uuidString).m4a"
                let recorder = try AVAudioRecorder(url: directory.appendingPathComponent(filename), settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                    AVEncoderBitRateKey: 96_000
                ])
                recorder.delegate = self
                guard recorder.prepareToRecord(), recorder.record() else { throw AudioFailure.recording }
                self.recorder = recorder
                let previousArchive = self.archive
                self.archive.text = acceptedText
                self.archive.pending = PendingRecording(filename: filename, mode: mode, baseText: acceptedText)
                self.archive.transcription = nil
                guard self.persist() else {
                    recorder.stop()
                    self.recorder = nil
                    self.archive = previousArchive
                    throw AudioFailure.storage
                }
                previousArchive.transcription?.parts.forEach { StoryTranscription.acknowledge(operationID: $0.operationID) }
                self.elapsed = 0
                self.isPreparing = false
                self.isRecording = true
                self.status = "Говорите обо всём, что важно. Запись закончится, когда вы нажмёте кнопку."
                self.clock = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled, let self, self.isRecording else { return }
                        self.elapsed = self.recorder?.currentTime ?? self.elapsed
                    }
                }
            } catch {
                guard self.operationID == operation else { return }
                self.isPreparing = false
                self.errorMessage = error.localizedDescription
                self.deactivateSession()
            }
        }
    }

    func finishRecording() {
        guard isRecording else { return }
        finishRecorder()
        retryTranscription(explicitRetry: false)
    }

    func retranscribeAccepted(acceptedText: String) {
        guard !isBusy, !hasPendingRecording, !archive.accepted.isEmpty else { return }
        archive.transcription = TranscriptionBatch(
            id: UUID(), mode: .replace, baseText: acceptedText, context: transcriptionContext,
            parts: archive.accepted.map { TranscriptionPart(filename: $0.filename, operationID: UUID()) }
        )
        guard persist() else { archive.transcription = nil; return }
        retryTranscription(explicitRetry: false)
    }

    func retryTranscription(explicitRetry: Bool = true) {
        guard !isBusy, let directory else { return }
        let previousBatch = archive.transcription
        if archive.transcription == nil, let pending = archive.pending {
            archive.transcription = TranscriptionBatch(
                id: UUID(), mode: pending.mode, baseText: pending.baseText, context: transcriptionContext,
                parts: [TranscriptionPart(filename: pending.filename, operationID: UUID())]
            )
        }
        guard var batch = archive.transcription else { return }
        var retiredOperations: [UUID] = []
        if explicitRetry {
            for index in batch.parts.indices where batch.parts[index].failed == true {
                retiredOperations.append(batch.parts[index].operationID)
                batch.parts[index].operationID = UUID()
                batch.parts[index].failed = nil
            }
        }
        archive.transcription = batch
        guard persist() else {
            archive.transcription = previousBatch
            return
        }
        retiredOperations.forEach { StoryTranscription.acknowledge(operationID: $0) }
        stopPlayback()
        isTranscribing = true
        errorMessage = nil
        status = "Распознаём весь ответ…"
        let operation = UUID()
        operationID = operation
        let context = contextID
        workflow = Task { [weak self] in
            guard let self else { return }
            do {
                for index in batch.parts.indices {
                    guard self.operationID == operation, !Task.isCancelled else { return }
                    // A completed file is durable before its transport cache is acknowledged.
                    // Retrying a later file never pays to transcribe the successful files again.
                    if batch.parts[index].transcript != nil { continue }
                    let part = batch.parts[index]
                    self.status = batch.parts.count == 1 ? "Распознаём всю запись…" : "Распознаём запись \(index + 1) из \(batch.parts.count)…"
                    do {
                        let result = try await StoryTranscription.transcribe(
                            fileURL: directory.appendingPathComponent(part.filename),
                            operationID: part.operationID, context: batch.context
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard self.operationID == operation, !Task.isCancelled else { return }
                        guard !result.isEmpty else { throw AudioFailure.empty }
                        batch.parts[index].transcript = result
                        batch.parts[index].failed = nil
                        self.archive.transcription = batch
                        guard self.persist() else { throw AudioFailure.storage }
                        StoryTranscription.acknowledge(operationID: part.operationID)
                    } catch {
                        guard self.operationID == operation, !Task.isCancelled else { return }
                        if !(error is CancellationError) {
                            batch.parts[index].failed = true
                            self.archive.transcription = batch
                            self.persist()
                        }
                        throw error
                    }
                }
                guard self.operationID == operation, !Task.isCancelled else { return }
                let transcript = batch.parts.compactMap(\.transcript).joined(separator: "\n\n")
                guard !transcript.isEmpty else { throw AudioFailure.empty }
                let answer = batch.mode == .append && !batch.baseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? batch.baseText + "\n\n" + transcript : transcript
                let parts = batch.parts.map { AudioPart(filename: $0.filename, transcript: $0.transcript ?? "") }
                let previousArchive = self.archive
                if batch.mode == .append && !batch.baseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.archive.accepted.append(contentsOf: parts)
                } else { self.archive.accepted = parts }
                self.archive.pending = nil
                self.archive.transcription = nil
                self.archive.text = answer
                guard self.persist() else {
                    self.archive = previousArchive
                    throw AudioFailure.storage
                }
                self.isTranscribing = false
                self.status = "Расшифровка готова. Проверьте текст перед продолжением."
                self.completedAnswer = CompletedAnswer(contextID: context, baseText: batch.baseText, text: answer)
            } catch {
                guard self.operationID == operation else { return }
                self.isTranscribing = false
                if !(error is CancellationError) {
                    self.errorMessage = error.localizedDescription
                    self.status = "Запись и предыдущий ответ сохранены. Можно повторить распознавание или переписать ответ."
                }
            }
        }
    }

    /// Stop hardware promptly on interruptions/backgrounding. Never replace accepted text with a partial result.
    func suspend(resumeWhenActive: Bool = false) {
        let wasWorking = isRecording || isTranscribing
        if isRecording { finishRecorder() }
        operationID = UUID()
        workflow?.cancel()
        workflow = nil
        isPreparing = false
        isTranscribing = false
        stopPlayback()
        shouldResume = resumeWhenActive && wasWorking && hasPendingRecording
        if wasWorking { status = "Запись сохранена. Распознавание можно продолжить." }
        deactivateSession()
    }

    func resumeIfNeeded() {
        guard shouldResume else { return }
        shouldResume = false
        retryTranscription(explicitRetry: false)
    }

    func togglePlayback(acceptedOnly: Bool = false) {
        if isPlaying { stopPlayback(); return }
        guard !isBusy, let directory else { return }
        errorMessage = nil
        if let pending = archive.pending, !acceptedOnly {
            playbackQueue = [directory.appendingPathComponent(pending.filename)]
        } else {
            playbackQueue = archive.accepted.map { directory.appendingPathComponent($0.filename) }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            ownsAudioSession = true
            try playNextPart()
        } catch {
            stopPlayback()
            errorMessage = "Не удалось прослушать запись. \(error.localizedDescription)"
        }
    }

    private func playNextPart() throws {
        guard !playbackQueue.isEmpty else { stopPlayback(); return }
        let url = playbackQueue.removeFirst()
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        self.player = player
        guard player.play() else { throw AudioFailure.missingFile }
        isPlaying = true
    }

    private func stopPlayback() {
        player?.stop()
        player = nil
        playbackQueue = []
        if !isRecording { deactivateSession() }
        isPlaying = false
    }

    private func finishRecorder() {
        elapsed = recorder?.currentTime ?? elapsed
        isRecording = false
        clock?.cancel()
        clock = nil
        recorder?.stop()
        recorder = nil
        persist()
        deactivateSession()
    }

    private func requestPermissions() async throws {
        let microphone = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard microphone else { throw AudioFailure.microphonePermission }
    }

    @discardableResult
    private func persist() -> Bool {
        guard let directory else { return false }
        do {
            try JSONEncoder().encode(archive).write(to: directory.appendingPathComponent("answer.json"), options: .atomic)
            return true
        } catch {
            errorMessage = "Не удалось сохранить голосовой ответ. \(error.localizedDescription)"
            return false
        }
    }

    private func deactivateSession() {
        guard ownsAudioSession else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        ownsAudioSession = false
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.suspend()
            self.errorMessage = "Запись прервалась. Сохранённую часть можно прослушать; предыдущий ответ сохранён."
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder, self.isRecording else { return }
            self.suspend()
            self.status = flag ? "Запись сохранена. Нажмите «Продолжить распознавание»." : "Запись прервалась. Попробуйте прослушать сохранённый звук или записать ответ снова."
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            do { try self.playNextPart() }
            catch {
                self.stopPlayback()
                self.errorMessage = "Не удалось прослушать следующую часть ответа."
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            self.stopPlayback()
            self.errorMessage = "Не удалось прочитать звук. Текст ответа сохранён."
        }
    }
}
