import SwiftUI
import UIKit
import AVFoundation
import MediaPlayer
import NaturalLanguage
import Observation

@Observable
final class ShellSpeechController {
    enum Mode: Equatable {
        case idle
        case book
        case selection
    }

    private(set) var mode: Mode = .idle
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var sleepDeadline: Date?
    private(set) var currentText: String?
    private(set) var voiceCatalogVersion = 0

    var isActive: Bool { mode != .idle }

    @ObservationIgnored weak var session: ReaderSession?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let proxy = ShellSpeechDelegateProxy()
    @ObservationIgnored private let remote = ShellRemoteCommandBridge()
    @ObservationIgnored private var queue: [SpeechSegment] = []
    @ObservationIgnored private var index = 0
    @ObservationIgnored private var currentUtterance: AVSpeechUtterance?
    @ObservationIgnored private var currentUtteranceID: ObjectIdentifier?
    @ObservationIgnored private var reachedEnd = false
    @ObservationIgnored private var awaitingMore = false
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastLanguage: String?
    @ObservationIgnored private var voiceCache: [String: AVSpeechSynthesisVoice] = [:]
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var lastProgression: Double?
    @ObservationIgnored private var selectionLanguage: String?
    @ObservationIgnored private var voiceGroupsCache: [ShellVoiceGroup]?
    @ObservationIgnored private var voicesObserver: NSObjectProtocol?

    static let rates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    static let sleepTimerOptions: [Int] = [0, 5, 10, 15, 30, 45, 60, 90]

    init() {
        synthesizer.delegate = proxy
        proxy.controller = self
        voicesObserver = NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.availableVoicesDidChange()
            }
        }
    }

    isolated deinit {
        remote.uninstall()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let voicesObserver {
            NotificationCenter.default.removeObserver(voicesObserver)
        }
    }

    func startReading() {
        guard let session, let engine = session.engine, engine.supportsSpeech, session.status.isReady else { return }
        stop()
        mode = .book
        isPlaying = true
        isLoading = true
        prepareAudio()
        restartSleepTimer()
        loadArtwork()
        let from = session.status.locator
        fetchTask = Task { [weak self] in
            let batch = await engine.speechSegments(from: from, maxCount: 40)
            guard let self, !Task.isCancelled, self.mode == .book else { return }
            self.fetchTask = nil
            let usable = batch.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !usable.isEmpty else {
                self.stop()
                self.session?.showToast(String(localized: "There's no text to read aloud here."), systemImage: "speaker.slash")
                return
            }
            self.queue = usable
            self.index = 0
            self.speakCurrent()
        }
    }

    func speakSelection(_ text: String, language: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stop()
        mode = .selection
        selectionLanguage = language
        prepareAudio()
        loadArtwork()
        currentText = trimmed
        speak(text: String(trimmed.prefix(6000)), language: language)
        updateNowPlaying(progression: session?.status.progression)
    }

    func pause() {
        guard isActive, isPlaying else { return }
        if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
        }
        isPlaying = false
        refreshNowPlayingRate()
    }

    func resume() {
        guard isActive, !isPlaying else { return }
        prepareAudio()
        isPlaying = true
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
        } else if mode == .book {
            if currentUtteranceID == nil { speakCurrent() }
        } else {
            stop()
            return
        }
        if sleepDeadline == nil { restartSleepTimer() }
        refreshNowPlayingRate()
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func skipForward() {
        guard mode == .book else { return }
        cancelCurrentUtterance()
        index = min(index + 1, queue.count)
        isPlaying = true
        speakCurrent()
    }

    func skipBackward() {
        guard mode == .book else { return }
        cancelCurrentUtterance()
        index = max(0, index - 1)
        isPlaying = true
        speakCurrent()
    }

    func setRate(_ rate: Double) {
        AppSettings.shared.ttsRate = min(max(rate, 0.25), 3)
        guard mode == .book, isPlaying, currentUtteranceID != nil else { return }
        cancelCurrentUtterance()
        speakCurrent()
    }

    func setVoice(_ identifier: String?) {
        let settings = AppSettings.shared
        guard settings.ttsVoiceIdentifier != identifier else { return }
        settings.ttsVoiceIdentifier = identifier
        restartCurrentUtterance()
    }

    var selectedVoiceIdentifier: String? {
        _ = voiceCatalogVersion
        guard let identifier = AppSettings.shared.ttsVoiceIdentifier, AVSpeechSynthesisVoice(identifier: identifier) != nil else { return nil }
        return identifier
    }

    var selectedVoiceName: String? {
        selectedVoiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0)?.name }
    }

    var voiceGroups: [ShellVoiceGroup] {
        _ = voiceCatalogVersion
        if let voiceGroupsCache { return voiceGroupsCache }
        let built = ShellVoiceCatalog.groups(from: AVSpeechSynthesisVoice.speechVoices())
        voiceGroupsCache = built
        return built
    }

    func voiceMenuLayout() -> ShellVoiceMenuLayout {
        ShellVoiceCatalog.layout(groups: voiceGroups, preferredLanguages: preferredVoiceLanguages, selectedIdentifier: selectedVoiceIdentifier)
    }

    private var preferredVoiceLanguages: [String] {
        var result: [String] = []
        func add(_ value: String?) {
            guard let value else { return }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            guard !normalized.isEmpty, !result.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) else { return }
            result.append(normalized)
        }
        add(session?.book?.language)
        add(lastLanguage)
        for language in Locale.preferredLanguages {
            add(language)
        }
        add(Locale.current.identifier)
        return result
    }

    private func availableVoicesDidChange() {
        voiceGroupsCache = nil
        voiceCache = [:]
        voiceCatalogVersion += 1
    }

    private func restartCurrentUtterance() {
        guard isPlaying, currentUtteranceID != nil else { return }
        switch mode {
        case .idle:
            break
        case .book:
            cancelCurrentUtterance()
            speakCurrent()
        case .selection:
            guard let text = currentText else { return }
            cancelCurrentUtterance()
            speak(text: String(text.prefix(6000)), language: selectionLanguage)
        }
    }

    func setSleepTimer(minutes: Int) {
        AppSettings.shared.ttsTimerMinutes = max(0, minutes)
        restartSleepTimer()
    }

    func stop() {
        let wasActive = mode != .idle
        mode = .idle
        fetchTask?.cancel()
        fetchTask = nil
        sleepTask?.cancel()
        sleepTask = nil
        sleepDeadline = nil
        cancelCurrentUtterance()
        queue = []
        index = 0
        reachedEnd = false
        awaitingMore = false
        isPlaying = false
        isLoading = false
        currentText = nil
        lastProgression = nil
        selectionLanguage = nil
        guard wasActive else { return }
        session?.engine?.highlightSpeech(nil)
        remote.uninstall()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        removeObservers()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func utteranceDidStart(_ id: ObjectIdentifier) {
        guard id == currentUtteranceID else { return }
        session?.noteInteraction()
    }

    func utteranceDidEnd(_ id: ObjectIdentifier, finished: Bool) {
        guard id == currentUtteranceID else { return }
        currentUtteranceID = nil
        currentUtterance = nil
        guard finished else { return }
        switch mode {
        case .idle:
            break
        case .selection:
            stop()
        case .book:
            index += 1
            if isPlaying { speakCurrent() }
        }
    }

    private func speakCurrent() {
        guard mode == .book, isPlaying else { return }
        trimQueueIfNeeded()
        while queue.indices.contains(index), queue[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            index += 1
        }
        guard queue.indices.contains(index) else {
            if reachedEnd {
                finishBook()
            } else {
                awaitingMore = true
                isLoading = true
                requestMore()
            }
            return
        }
        isLoading = false
        let segment = queue[index]
        currentText = segment.text
        speak(text: segment.text, language: segment.language)
        session?.engine?.highlightSpeech(segment)
        updateNowPlaying(progression: segment.locator.progression)
        if queue.count - index <= 8 { requestMore() }
    }

    private func requestMore() {
        guard mode == .book, !reachedEnd, fetchTask == nil else { return }
        guard let engine = session?.engine, let last = queue.last else {
            if queue.isEmpty { finishBook() }
            return
        }
        fetchTask = Task { [weak self] in
            let batch = await engine.speechSegments(from: last.locator, maxCount: 40)
            guard let self, !Task.isCancelled else { return }
            self.fetchTask = nil
            guard self.mode == .book else { return }
            let next = Self.continuation(after: last, in: batch).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if next.isEmpty {
                self.reachedEnd = true
            } else {
                self.queue.append(contentsOf: next)
            }
            if self.awaitingMore {
                self.awaitingMore = false
                if self.isPlaying {
                    self.speakCurrent()
                } else {
                    self.isLoading = false
                }
            }
        }
    }

    private func trimQueueIfNeeded() {
        guard index > 240 else { return }
        let drop = min(index - 40, queue.count)
        queue.removeFirst(drop)
        index -= drop
    }

    private func finishBook() {
        stop()
        session?.showToast(String(localized: "Finished Reading Aloud"), systemImage: "checkmark.circle")
    }

    nonisolated static func continuation(after last: SpeechSegment, in batch: [SpeechSegment]) -> [SpeechSegment] {
        if let i = batch.lastIndex(where: { $0.locator == last.locator && $0.text == last.text }) {
            return Array(batch[(i + 1)...])
        }
        return batch.filter { isAfter($0, last) }
    }

    nonisolated static func isAfter(_ a: SpeechSegment, _ b: SpeechSegment) -> Bool {
        if a.locator.index != b.locator.index {
            return a.locator.index > b.locator.index
        }
        if let x = a.anchor?.start ?? a.locator.textOffset, let y = b.anchor?.start ?? b.locator.textOffset {
            return x > y
        }
        return a.locator.progression > b.locator.progression
    }

    private var speechRate: Float {
        let base = AVSpeechUtteranceDefaultSpeechRate * Float(AppSettings.shared.ttsRate)
        return min(max(base, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    private func speak(text: String, language: String?) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = speechRate
        utterance.pitchMultiplier = Float(min(max(AppSettings.shared.ttsPitch, 0.5), 2.0))
        utterance.voice = voice(for: text, hint: language)
        utterance.postUtteranceDelay = 0.04
        currentUtterance = utterance
        currentUtteranceID = ObjectIdentifier(utterance)
        isPlaying = true
        synthesizer.speak(utterance)
    }

    private func cancelCurrentUtterance() {
        currentUtteranceID = nil
        currentUtterance = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func voice(for text: String, hint: String?) -> AVSpeechSynthesisVoice? {
        let settings = AppSettings.shared
        var language = hint ?? session?.book?.language
        if settings.ttsMultilingual, let detected = detectLanguage(text) {
            language = detected
        }
        if let identifier = settings.ttsVoiceIdentifier, let chosen = AVSpeechSynthesisVoice(identifier: identifier) {
            guard settings.ttsMultilingual, let language else { return chosen }
            if ShellVoiceCatalog.baseLanguage(chosen.language) == ShellVoiceCatalog.baseLanguage(language) { return chosen }
        }
        return bestVoice(for: language ?? Locale.current.identifier)
    }

    private func detectLanguage(_ text: String) -> String? {
        guard text.count >= 12 else { return lastLanguage }
        let recognizer = NLLanguageRecognizer()
        if let hint = session?.book?.language {
            let base = ShellVoiceCatalog.baseLanguage(hint)
            recognizer.languageHints = [NLLanguage(rawValue: base): 0.6]
        }
        recognizer.processString(String(text.prefix(600)))
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else { return lastLanguage }
        let hypotheses = recognizer.languageHypotheses(withMaximum: 1)
        if let confidence = hypotheses[dominant], confidence < 0.45 { return lastLanguage ?? dominant.rawValue }
        lastLanguage = dominant.rawValue
        return dominant.rawValue
    }

    private func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let base = ShellVoiceCatalog.baseLanguage(language)
        if let cached = voiceCache[base] { return cached }
        let normalized = language.replacingOccurrences(of: "_", with: "-")
        let preferredRegion = normalized.contains("-") ? normalized : Locale.current.region.map { "\(base)-\($0.identifier)" }
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            ShellVoiceCatalog.baseLanguage($0.language) == base
                && !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let best = candidates.max { lhs, rhs in
            let l = Self.score(lhs, preferredRegion: preferredRegion)
            let r = Self.score(rhs, preferredRegion: preferredRegion)
            return l < r
        } ?? AVSpeechSynthesisVoice(language: normalized) ?? AVSpeechSynthesisVoice(language: base)
        if let best { voiceCache[base] = best }
        return best
    }

    private static func score(_ voice: AVSpeechSynthesisVoice, preferredRegion: String?) -> Int {
        var value = voice.quality.rawValue * 10
        if let preferredRegion, voice.language.caseInsensitiveCompare(preferredRegion) == .orderedSame {
            value += 5
        }
        return value
    }

    private func restartSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        let minutes = AppSettings.shared.ttsTimerMinutes
        guard minutes > 0, mode == .book else {
            sleepDeadline = nil
            return
        }
        let duration = TimeInterval(minutes * 60)
        sleepDeadline = Date().addingTimeInterval(duration)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self else { return }
            self.sleepTask = nil
            self.sleepDeadline = nil
            self.pause()
            self.session?.showToast(String(localized: "Sleep Timer Ended"), systemImage: "moon.zzz.fill")
        }
    }

    private func prepareAudio() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .spokenAudio, options: [])
        try? audio.setActive(true)
        if observers.isEmpty { installObservers() }
        remote.install { [weak self] command in
            let target = self
            Task { @MainActor in
                target?.handleRemote(command)
            }
        }
    }

    private func handleRemote(_ command: ShellRemoteCommand) {
        switch command {
        case .play: resume()
        case .pause: pause()
        case .toggle: togglePlayPause()
        case .next: skipForward()
        case .previous: skipBackward()
        }
    }

    private func installObservers() {
        let center = NotificationCenter.default
        let interruption = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }
        let route = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reasonRaw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated {
                self?.pause()
            }
        }
        observers = [interruption, route]
    }

    private func removeObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
            if isPlaying { pause() }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            if options.contains(.shouldResume), resumeAfterInterruption {
                resume()
            }
            resumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func loadArtwork() {
        guard artwork == nil, let session else { return }
        if let image = LibraryStore.shared.coverImage(for: session.bookID) {
            artwork = ShellArtworkFactory.make(image)
        }
    }

    private func updateNowPlaying(progression: Double?) {
        guard let session, let book = session.book else { return }
        lastProgression = progression
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = book.title
        if !book.displayAuthors.isEmpty {
            info[MPMediaItemPropertyArtist] = book.displayAuthors
        }
        if let chapter = session.status.chapterTitle, !chapter.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = chapter
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        if let progression {
            info[MPNowPlayingInfoPropertyPlaybackProgress] = Float(ShellMath.unit(progression))
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func refreshNowPlayingRate() {
        guard isActive else { return }
        updateNowPlaying(progression: lastProgression)
    }
}

struct ShellVoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality
    let isPersonal: Bool

    var detail: String? {
        if isPersonal { return String(localized: "Personal Voice") }
        switch quality {
        case .premium: return String(localized: "Premium")
        case .enhanced: return String(localized: "Enhanced")
        default: return nil
        }
    }
}

struct ShellVoiceGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let baseLanguage: String
    let voices: [ShellVoiceOption]
}

struct ShellVoiceMenuLayout {
    var inline: [ShellVoiceGroup] = []
    var related: [ShellVoiceGroup] = []
    var other: [ShellVoiceGroup] = []

    var isEmpty: Bool { inline.isEmpty && related.isEmpty && other.isEmpty }
}

enum ShellVoiceCatalog {
    static func baseLanguage(_ language: String) -> String {
        let base = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? language.lowercased()
        if base.count == 3, let alpha2 = Locale.LanguageCode(base).identifier(.alpha2) {
            return alpha2.lowercased()
        }
        return base
    }

    static func groups(from voices: [AVSpeechSynthesisVoice]) -> [ShellVoiceGroup] {
        var byLanguage: [String: [ShellVoiceOption]] = [:]
        var seen: Set<String> = []
        let ordered = voices.sorted { lhs, rhs in
            isReducedVariant(lhs.identifier) == isReducedVariant(rhs.identifier) ? false : !isReducedVariant(lhs.identifier)
        }
        for voice in ordered where !voice.voiceTraits.contains(.isNoveltyVoice) {
            let isPersonal = voice.voiceTraits.contains(.isPersonalVoice)
            let key = "\(voice.language)|\(voice.name)|\(voice.quality.rawValue)|\(isPersonal)"
            guard seen.insert(key).inserted else { continue }
            let option = ShellVoiceOption(
                id: voice.identifier,
                name: voice.name,
                language: voice.language,
                quality: voice.quality,
                isPersonal: isPersonal
            )
            byLanguage[voice.language, default: []].append(option)
        }
        let groups = byLanguage.map { language, options in
            ShellVoiceGroup(
                id: language,
                title: Locale.current.localizedString(forIdentifier: language) ?? language,
                baseLanguage: baseLanguage(language),
                voices: options.sorted { lhs, rhs in
                    if lhs.isPersonal != rhs.isPersonal { return lhs.isPersonal }
                    if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            )
        }
        return groups.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func isReducedVariant(_ identifier: String) -> Bool {
        identifier.localizedCaseInsensitiveContains("super-compact")
    }

    static func layout(groups: [ShellVoiceGroup], preferredLanguages: [String], selectedIdentifier: String?) -> ShellVoiceMenuLayout {
        var bases: [String] = []
        for language in preferredLanguages {
            let base = baseLanguage(language)
            if !bases.contains(base) { bases.append(base) }
        }
        var layout = ShellVoiceMenuLayout()
        var remaining = groups
        for base in bases {
            let matching = remaining.filter { $0.baseLanguage == base }
            guard !matching.isEmpty else { continue }
            let primary = bestGroup(in: matching, preferredLanguages: preferredLanguages)
            if layout.inline.isEmpty, let primary {
                layout.inline.append(primary)
            }
            for group in matching where group.id != layout.inline.first?.id {
                layout.related.append(group)
            }
            remaining.removeAll { $0.baseLanguage == base }
        }
        layout.other = remaining
        if let selectedIdentifier, !layout.inline.contains(where: { $0.voices.contains { $0.id == selectedIdentifier } }) {
            if let index = layout.related.firstIndex(where: { $0.voices.contains { $0.id == selectedIdentifier } }) {
                layout.inline.append(layout.related.remove(at: index))
            } else if let index = layout.other.firstIndex(where: { $0.voices.contains { $0.id == selectedIdentifier } }) {
                layout.inline.append(layout.other.remove(at: index))
            }
        }
        return layout
    }

    private static func bestGroup(in groups: [ShellVoiceGroup], preferredLanguages: [String]) -> ShellVoiceGroup? {
        for language in preferredLanguages where language.contains("-") {
            if let exact = groups.first(where: { $0.id.caseInsensitiveCompare(language) == .orderedSame }) {
                return exact
            }
        }
        if let region = Locale.current.region?.identifier {
            if let local = groups.first(where: { $0.id.uppercased().hasSuffix("-\(region.uppercased())") }) {
                return local
            }
        }
        return groups.max { lhs, rhs in
            score(lhs) < score(rhs)
        }
    }

    private static func score(_ group: ShellVoiceGroup) -> Int {
        group.voices.reduce(0) { $0 + $1.quality.rawValue * 2 + 1 }
    }
}

nonisolated final class ShellSpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    weak var controller: ShellSpeechController?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let target = controller
        Task { @MainActor in
            target?.utteranceDidStart(id)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let target = controller
        Task { @MainActor in
            target?.utteranceDidEnd(id, finished: true)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let target = controller
        Task { @MainActor in
            target?.utteranceDidEnd(id, finished: false)
        }
    }
}

nonisolated enum ShellRemoteCommand: Sendable {
    case play
    case pause
    case toggle
    case next
    case previous
}

nonisolated final class ShellRemoteCommandBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var registrations: [(MPRemoteCommand, Any)] = []

    func install(_ handler: @escaping @Sendable (ShellRemoteCommand) -> Void) {
        uninstall()
        let center = MPRemoteCommandCenter.shared()
        let pairs: [(MPRemoteCommand, ShellRemoteCommand)] = [
            (center.playCommand, .play),
            (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .toggle),
            (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .previous)
        ]
        var added: [(MPRemoteCommand, Any)] = []
        for (command, kind) in pairs {
            command.isEnabled = true
            let token = command.addTarget { _ in
                handler(kind)
                return .success
            }
            added.append((command, token))
        }
        lock.lock()
        registrations = added
        lock.unlock()
    }

    func uninstall() {
        lock.lock()
        let current = registrations
        registrations = []
        lock.unlock()
        for (command, token) in current {
            command.removeTarget(token)
        }
    }
}

nonisolated enum ShellArtworkFactory {
    static func make(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
