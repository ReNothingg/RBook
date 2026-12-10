import Foundation
import Observation
import UIKit

nonisolated enum ScanScope: String, Codable, CaseIterable, Sendable {
    case everywhere
    case downloads
    case selectedFolders
}

nonisolated enum TXTDetection: String, Codable, CaseIterable, Sendable {
    case allow
    case ignoreSmall
    case disable
}

nonisolated enum AppAppearance: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark
}

nonisolated enum PagingMode: String, Codable, CaseIterable, Sendable {
    case horizontal
    case vertical
}

nonisolated enum PageIndicatorStyle: String, Codable, CaseIterable, Sendable {
    case hidden
    case line
    case lineWithPosition
    case pageNumber
}

nonisolated enum TapZoneScheme: String, Codable, CaseIterable, Sendable {
    case scheme1
    case scheme2
    case scheme3
    case disabled
}

nonisolated enum TapZoneAction: String, Codable, Sendable {
    case previousPage
    case nextPage
    case toggleMenu
    case none
}

nonisolated enum ReaderColorScheme: String, Codable, CaseIterable, Sendable, Identifiable {
    case day
    case sepia
    case dusk
    case night
    case console

    var id: String { rawValue }

    var isDark: Bool {
        switch self {
        case .day, .sepia: false
        case .dusk, .night, .console: true
        }
    }

    var backgroundHex: String {
        switch self {
        case .day: "#FFFFFF"
        case .sepia: "#F4ECD8"
        case .dusk: "#2B2B2E"
        case .night: "#000000"
        case .console: "#0B0F0B"
        }
    }

    var textHex: String {
        switch self {
        case .day: "#1C1C1E"
        case .sepia: "#5B4636"
        case .dusk: "#D6D6D6"
        case .night: "#B8B8B8"
        case .console: "#4AF626"
        }
    }

    var linkHex: String {
        switch self {
        case .day: "#007AFF"
        case .sepia: "#8A5A2B"
        case .dusk: "#64A8FF"
        case .night: "#4D8FE0"
        case .console: "#9CFF8A"
        }
    }

    var secondaryTextHex: String {
        switch self {
        case .day: "#6E6E73"
        case .sepia: "#8B7663"
        case .dusk: "#9A9A9E"
        case .night: "#6E6E73"
        case .console: "#2E9C18"
        }
    }
}

nonisolated enum ReaderFont: String, Codable, CaseIterable, Sendable, Identifiable {
    case publisher
    case newYork
    case georgia
    case charter
    case palatino
    case iowan
    case times
    case sanFrancisco
    case helvetica
    case avenir
    case openDyslexicLike
    case menlo

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .publisher: String(localized: "Original")
        case .newYork: "New York"
        case .georgia: "Georgia"
        case .charter: "Charter"
        case .palatino: "Palatino"
        case .iowan: "Iowan Old Style"
        case .times: "Times New Roman"
        case .sanFrancisco: "San Francisco"
        case .helvetica: "Helvetica Neue"
        case .avenir: "Avenir Next"
        case .openDyslexicLike: String(localized: "Rounded")
        case .menlo: "Menlo"
        }
    }

    var cssFamily: String? {
        switch self {
        case .publisher: nil
        case .newYork: "ui-serif, 'New York', serif"
        case .georgia: "Georgia, serif"
        case .charter: "Charter, 'Bitstream Charter', serif"
        case .palatino: "Palatino, 'Palatino Linotype', serif"
        case .iowan: "'Iowan Old Style', serif"
        case .times: "'Times New Roman', Times, serif"
        case .sanFrancisco: "-apple-system, system-ui, sans-serif"
        case .helvetica: "'Helvetica Neue', Helvetica, sans-serif"
        case .avenir: "'Avenir Next', Avenir, sans-serif"
        case .openDyslexicLike: "ui-rounded, 'SF Pro Rounded', sans-serif"
        case .menlo: "ui-monospace, Menlo, monospace"
        }
    }
}

nonisolated enum TextAlignmentMode: String, Codable, CaseIterable, Sendable {
    case publisher
    case justify
    case left
}

nonisolated enum TextDirectionMode: String, Codable, CaseIterable, Sendable {
    case auto
    case leftToRight
    case rightToLeft
}

nonisolated enum FixedZoomMode: String, Codable, CaseIterable, Sendable {
    case fitWidth
    case fitPage
}

nonisolated struct ReflowSettings: Codable, Hashable, Sendable {
    var colorScheme: ReaderColorScheme = .day
    var font: ReaderFont = .publisher
    var fontSize: Double = 20
    var lineHeight: Double = 1.5
    var horizontalMargin: Double = 40
    var verticalMargin: Double = 32
    var paragraphSpacing: Double = 0.4
    var paragraphIndent: Double = 1.5
    var textAlignment: TextAlignmentMode = .justify
    var hyphenation: Bool = true
    var boldText: Bool = false
    var paging: PagingMode = .horizontal
    var twoColumnsInLandscape: Bool = true
    var textDirection: TextDirectionMode = .auto
    var usePublisherStyles: Bool = true
}

nonisolated struct FixedLayoutSettings: Codable, Hashable, Sendable {
    var colorScheme: ReaderColorScheme = .day
    var paging: PagingMode = .vertical
    var invertImagesInNight: Bool = false
    var singleColumnMode: Bool = false
    var zoomMode: FixedZoomMode = .fitWidth
    var twoPagesInLandscape: Bool = true
    var skipCover: Bool = false
    var textDirection: TextDirectionMode = .leftToRight
    var showPageMargins: Bool = true
}

nonisolated struct PencilSettings: Codable, Hashable, Sendable {
    var drawsImmediately: Bool = true
    var pencilOnlyDrawing: Bool = true
    var pencilHighlightsText: Bool = false
    var defaultHighlightColor: HighlightColor = .yellow
    var hoverPreview: Bool = true
}

nonisolated enum TranslatorChoice: String, Codable, CaseIterable, Sendable {
    case appleTranslate
    case googleTranslateWeb
    case yandexTranslateWeb
    case deepLWeb
    case none
}

nonisolated enum DictionaryChoice: String, Codable, CaseIterable, Sendable {
    case system
    case wiktionary
    case wikipedia
    case none
}

nonisolated enum WebSearchChoice: String, Codable, CaseIterable, Sendable {
    case google
    case yandex
    case duckDuckGo
    case bing
    case ecosia
    case none

    func url(for query: String) -> URL? {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        switch self {
        case .google: return URL(string: "https://www.google.com/search?q=\(q)")
        case .yandex: return URL(string: "https://yandex.ru/search/?text=\(q)")
        case .duckDuckGo: return URL(string: "https://duckduckgo.com/?q=\(q)")
        case .bing: return URL(string: "https://www.bing.com/search?q=\(q)")
        case .ecosia: return URL(string: "https://www.ecosia.org/search?q=\(q)")
        case .none: return nil
        }
    }
}

nonisolated struct ReaderAppearance: Hashable, Sendable {
    var reflow: ReflowSettings
    var fixed: FixedLayoutSettings
    var pencil: PencilSettings
    var pageAnimation: Bool
    var defaultHighlightColor: HighlightColor { pencil.defaultHighlightColor }
}

@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isLoading = true
    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []

    var appearance: AppAppearance = .system { didSet { store(appearance.rawValue, Key.appearance) } }
    var libraryLayout: LibraryLayout = .list { didSet { store(libraryLayout.rawValue, Key.libraryLayout) } }
    var librarySort: LibrarySortOrder = .recentlyOpened { didSet { store(librarySort.rawValue, Key.librarySort) } }
    var librarySortAscending: Bool = false { didSet { store(librarySortAscending, Key.librarySortAscending) } }
    var libraryFormatFilter: Set<BookFormat> = [] { didSet { store(libraryFormatFilter.map(\.rawValue).sorted(), Key.libraryFormatFilter) } }

    var scanAutoLaunch: Bool = true { didSet { store(scanAutoLaunch, Key.scanAutoLaunch) } }
    var scanScope: ScanScope = .everywhere { didSet { store(scanScope.rawValue, Key.scanScope) } }
    var scanExclusions: [String] = [] { didSet { store(scanExclusions, Key.scanExclusions) } }
    var txtDetection: TXTDetection = .allow { didSet { store(txtDetection.rawValue, Key.txtDetection) } }
    var showHiddenFiles: Bool = false { didSet { store(showHiddenFiles, Key.showHiddenFiles) } }

    var autoBackup: Bool = true { didSet { store(autoBackup, Key.autoBackup) } }
    var lastAutoBackupAt: Date? { didSet { store(lastAutoBackupAt, Key.lastAutoBackupAt) } }

    var openLastBookOnLaunch: Bool = false { didSet { store(openLastBookOnLaunch, Key.openLastBookOnLaunch) } }
    var fullscreenMode: Bool = true { didSet { store(fullscreenMode, Key.fullscreenMode) } }
    var brightnessGesture: Bool = false { didSet { store(brightnessGesture, Key.brightnessGesture) } }
    var dayNightTap: Bool = true { didSet { store(dayNightTap, Key.dayNightTap) } }
    var bookmarkTap: Bool = true { didSet { store(bookmarkTap, Key.bookmarkTap) } }
    var multiDocumentMode: Bool = false { didSet { store(multiDocumentMode, Key.multiDocumentMode) } }
    var keepScreenOn: Bool = true { didSet { store(keepScreenOn, Key.keepScreenOn) } }
    var keyboardPageTurning: Bool = true { didSet { store(keyboardPageTurning, Key.keyboardPageTurning) } }

    var pageAnimation: Bool = true { didSet { store(pageAnimation, Key.pageAnimation) } }
    var horizontalPageIndicator: PageIndicatorStyle = .lineWithPosition { didSet { store(horizontalPageIndicator.rawValue, Key.horizontalPageIndicator) } }
    var horizontalTapScheme: TapZoneScheme = .scheme1 { didSet { store(horizontalTapScheme.rawValue, Key.horizontalTapScheme) } }
    var verticalPageIndicator: PageIndicatorStyle = .hidden { didSet { store(verticalPageIndicator.rawValue, Key.verticalPageIndicator) } }
    var verticalTapScheme: TapZoneScheme = .disabled { didSet { store(verticalTapScheme.rawValue, Key.verticalTapScheme) } }

    var reflow: ReflowSettings = ReflowSettings() { didSet { storeJSON(reflow, Key.reflow) } }
    var fixed: FixedLayoutSettings = FixedLayoutSettings() { didSet { storeJSON(fixed, Key.fixed) } }
    var pencil: PencilSettings = PencilSettings() { didSet { storePencil() } }
    var readerBrightness: Double? { didSet { store(readerBrightness, Key.readerBrightness) } }

    var ttsVoiceIdentifier: String? { didSet { store(ttsVoiceIdentifier, Key.ttsVoiceIdentifier) } }
    var ttsRate: Double = 1.0 { didSet { store(ttsRate, Key.ttsRate) } }
    var ttsPitch: Double = 1.0 { didSet { store(ttsPitch, Key.ttsPitch) } }
    var ttsTimerMinutes: Int = 0 { didSet { store(ttsTimerMinutes, Key.ttsTimerMinutes) } }
    var ttsMultilingual: Bool = true { didSet { store(ttsMultilingual, Key.ttsMultilingual) } }

    var translator: TranslatorChoice = .appleTranslate { didSet { store(translator.rawValue, Key.translator) } }
    var translatorTargetLanguage: String = AppSettings.defaultTargetLanguage { didSet { store(translatorTargetLanguage, Key.translatorTargetLanguage) } }
    var dictionary: DictionaryChoice = .system { didSet { store(dictionary.rawValue, Key.dictionary) } }
    var webSearch: WebSearchChoice = .google { didSet { store(webSearch.rawValue, Key.webSearch) } }

    var parentalControlEnabled: Bool = false { didSet { store(parentalControlEnabled, Key.parentalControlEnabled) } }
    var kidsModeBookID: UUID? { didSet { store(kidsModeBookID?.uuidString, Key.kidsModeBookID) } }
    var readingStatisticsEnabled: Bool = true { didSet { store(readingStatisticsEnabled, Key.readingStatisticsEnabled) } }
    var lastOpenedBookID: UUID? { didSet { store(lastOpenedBookID?.uuidString, Key.lastOpenedBookID) } }
    var hasSeenTapHint: Bool = false { didSet { store(hasSeenTapHint, Key.hasSeenTapHint) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: Self.registeredDefaults)
        load()
        isLoading = false
        publishAppVersion()
        for name in [UserDefaults.didChangeNotification, UIApplication.didBecomeActiveNotification] {
            let task = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: name) {
                    guard !Task.isCancelled else { return }
                    self?.reloadFromDefaults()
                }
            }
            observationTasks.append(task)
        }
    }

    isolated deinit {
        for task in observationTasks { task.cancel() }
    }

    static var defaultTargetLanguage: String {
        Locale.current.language.languageCode?.identifier ?? "en"
    }

    var readerAppearance: ReaderAppearance {
        ReaderAppearance(reflow: reflow, fixed: fixed, pencil: pencil, pageAnimation: pageAnimation)
    }

    func pageIndicator(for paging: PagingMode) -> PageIndicatorStyle {
        paging == .horizontal ? horizontalPageIndicator : verticalPageIndicator
    }

    func tapScheme(for paging: PagingMode) -> TapZoneScheme {
        paging == .horizontal ? horizontalTapScheme : verticalTapScheme
    }

    static func tapAction(scheme: TapZoneScheme, x: Double, y: Double) -> TapZoneAction {
        switch scheme {
        case .disabled:
            return .toggleMenu
        case .scheme1:
            if x < 0.33 { return .previousPage }
            if x > 0.67 { return .nextPage }
            return .toggleMenu
        case .scheme2:
            if y < 0.33 { return .previousPage }
            if y > 0.67 { return .nextPage }
            return .toggleMenu
        case .scheme3:
            if x > 0.33 && x < 0.67 && y > 0.33 && y < 0.67 { return .toggleMenu }
            if x < 0.33 && y < 0.67 { return .previousPage }
            return .nextPage
        }
    }

    func resetReadingSettings() {
        reflow = ReflowSettings()
        fixed = FixedLayoutSettings()
    }

    static var systemSettingsURL: URL? {
        URL(string: UIApplication.openSettingsURLString)
    }

    enum Key {
        static let appearance = "appearance"
        static let libraryLayout = "libraryLayout"
        static let librarySort = "librarySort"
        static let librarySortAscending = "librarySortAscending"
        static let libraryFormatFilter = "libraryFormatFilter"
        static let scanAutoLaunch = "scanAutoLaunch"
        static let scanScope = "scanScope"
        static let scanExclusions = "scanExclusions"
        static let txtDetection = "txtDetection"
        static let showHiddenFiles = "showHiddenFiles"
        static let autoBackup = "autoBackup"
        static let lastAutoBackupAt = "lastAutoBackupAt"
        static let openLastBookOnLaunch = "openLastBookOnLaunch"
        static let fullscreenMode = "fullscreenMode"
        static let brightnessGesture = "brightnessGesture"
        static let dayNightTap = "dayNightTap"
        static let bookmarkTap = "bookmarkTap"
        static let multiDocumentMode = "multiDocumentMode"
        static let keepScreenOn = "keepScreenOn"
        static let keyboardPageTurning = "keyboardPageTurning"
        static let pageAnimation = "pageAnimation"
        static let horizontalPageIndicator = "horizontalPageIndicator"
        static let horizontalTapScheme = "horizontalTapScheme"
        static let verticalPageIndicator = "verticalPageIndicator"
        static let verticalTapScheme = "verticalTapScheme"
        static let reflow = "readerReflowSettings"
        static let fixed = "readerFixedSettings"
        static let pencilDrawsImmediately = "pencilDrawsImmediately"
        static let pencilOnlyDrawing = "pencilOnlyDrawing"
        static let pencilHighlightsText = "pencilHighlightsText"
        static let pencilHighlightColor = "pencilHighlightColor"
        static let pencilHoverPreview = "pencilHoverPreview"
        static let readerBrightness = "readerBrightness"
        static let ttsVoiceIdentifier = "ttsVoiceIdentifier"
        static let ttsRate = "ttsRate"
        static let ttsPitch = "ttsPitch"
        static let ttsTimerMinutes = "ttsTimerMinutes"
        static let ttsMultilingual = "ttsMultilingual"
        static let translator = "translator"
        static let translatorTargetLanguage = "translatorTargetLanguage"
        static let dictionary = "dictionary"
        static let webSearch = "webSearch"
        static let parentalControlEnabled = "parentalControlEnabled"
        static let kidsModeBookID = "kidsModeBookID"
        static let readingStatisticsEnabled = "readingStatisticsEnabled"
        static let lastOpenedBookID = "lastOpenedBookID"
        static let hasSeenTapHint = "hasSeenTapHint"
        static let appVersion = "appVersion"
    }

    static var registeredDefaults: [String: Any] {
        let p = PencilSettings()
        return [
            Key.appearance: AppAppearance.system.rawValue,
            Key.scanAutoLaunch: true,
            Key.scanScope: ScanScope.everywhere.rawValue,
            Key.txtDetection: TXTDetection.allow.rawValue,
            Key.showHiddenFiles: false,
            Key.autoBackup: true,
            Key.openLastBookOnLaunch: false,
            Key.fullscreenMode: true,
            Key.brightnessGesture: false,
            Key.dayNightTap: true,
            Key.bookmarkTap: true,
            Key.multiDocumentMode: false,
            Key.keepScreenOn: true,
            Key.keyboardPageTurning: true,
            Key.pageAnimation: true,
            Key.horizontalPageIndicator: PageIndicatorStyle.lineWithPosition.rawValue,
            Key.horizontalTapScheme: TapZoneScheme.scheme1.rawValue,
            Key.verticalPageIndicator: PageIndicatorStyle.hidden.rawValue,
            Key.verticalTapScheme: TapZoneScheme.disabled.rawValue,
            Key.pencilDrawsImmediately: p.drawsImmediately,
            Key.pencilOnlyDrawing: p.pencilOnlyDrawing,
            Key.pencilHighlightsText: p.pencilHighlightsText,
            Key.pencilHighlightColor: p.defaultHighlightColor.rawValue,
            Key.pencilHoverPreview: p.hoverPreview,
            Key.ttsRate: 1.0,
            Key.ttsPitch: 1.0,
            Key.ttsTimerMinutes: 0,
            Key.ttsMultilingual: true,
            Key.translator: TranslatorChoice.appleTranslate.rawValue,
            Key.translatorTargetLanguage: defaultTargetLanguage,
            Key.dictionary: DictionaryChoice.system.rawValue,
            Key.webSearch: WebSearchChoice.google.rawValue,
            Key.parentalControlEnabled: false,
            Key.readingStatisticsEnabled: true,
        ]
    }

    private func store(_ value: Any?, _ key: String) {
        guard !isLoading else { return }
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func storeJSON<T: Encodable>(_ value: T, _ key: String) {
        guard !isLoading, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private func storePencil() {
        guard !isLoading else { return }
        defaults.set(pencil.drawsImmediately, forKey: Key.pencilDrawsImmediately)
        defaults.set(pencil.pencilOnlyDrawing, forKey: Key.pencilOnlyDrawing)
        defaults.set(pencil.pencilHighlightsText, forKey: Key.pencilHighlightsText)
        defaults.set(pencil.defaultHighlightColor.rawValue, forKey: Key.pencilHighlightColor)
        defaults.set(pencil.hoverPreview, forKey: Key.pencilHoverPreview)
    }

    private func bool(_ key: String, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    private func double(_ key: String, _ fallback: Double) -> Double {
        if let n = defaults.object(forKey: key) as? NSNumber, n.doubleValue.isFinite { return n.doubleValue }
        if let s = defaults.string(forKey: key), let d = Double(s), d.isFinite { return d }
        return fallback
    }

    private func int(_ key: String, _ fallback: Int) -> Int {
        if let n = defaults.object(forKey: key) as? NSNumber { return n.intValue }
        if let s = defaults.string(forKey: key), let i = Int(s) { return i }
        return fallback
    }

    private func raw<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        guard let s = defaults.string(forKey: key), let v = T(rawValue: s) else { return fallback }
        return v
    }

    private func json<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func uuid(_ key: String) -> UUID? {
        defaults.string(forKey: key).flatMap(UUID.init(uuidString:))
    }

    private func assign<T: Equatable>(_ path: ReferenceWritableKeyPath<AppSettings, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func load() {
        migrateLegacyStorage()
        assign(\.appearance, raw(Key.appearance, AppAppearance.system))
        assign(\.libraryLayout, raw(Key.libraryLayout, LibraryLayout.list))
        assign(\.librarySort, raw(Key.librarySort, LibrarySortOrder.recentlyOpened))
        assign(\.librarySortAscending, bool(Key.librarySortAscending, false))
        assign(\.libraryFormatFilter, Set((defaults.stringArray(forKey: Key.libraryFormatFilter) ?? []).compactMap(BookFormat.init(rawValue:))))
        assign(\.scanAutoLaunch, bool(Key.scanAutoLaunch, true))
        assign(\.scanScope, raw(Key.scanScope, ScanScope.everywhere))
        assign(\.scanExclusions, defaults.stringArray(forKey: Key.scanExclusions) ?? [])
        assign(\.txtDetection, raw(Key.txtDetection, TXTDetection.allow))
        assign(\.showHiddenFiles, bool(Key.showHiddenFiles, false))
        assign(\.autoBackup, bool(Key.autoBackup, true))
        assign(\.lastAutoBackupAt, defaults.object(forKey: Key.lastAutoBackupAt) as? Date)
        assign(\.openLastBookOnLaunch, bool(Key.openLastBookOnLaunch, false))
        assign(\.fullscreenMode, bool(Key.fullscreenMode, true))
        assign(\.brightnessGesture, bool(Key.brightnessGesture, false))
        assign(\.dayNightTap, bool(Key.dayNightTap, true))
        assign(\.bookmarkTap, bool(Key.bookmarkTap, true))
        assign(\.multiDocumentMode, bool(Key.multiDocumentMode, false))
        assign(\.keepScreenOn, bool(Key.keepScreenOn, true))
        assign(\.keyboardPageTurning, bool(Key.keyboardPageTurning, true))
        assign(\.pageAnimation, bool(Key.pageAnimation, true))
        assign(\.horizontalPageIndicator, raw(Key.horizontalPageIndicator, PageIndicatorStyle.lineWithPosition))
        assign(\.horizontalTapScheme, raw(Key.horizontalTapScheme, TapZoneScheme.scheme1))
        assign(\.verticalPageIndicator, raw(Key.verticalPageIndicator, PageIndicatorStyle.hidden))
        assign(\.verticalTapScheme, raw(Key.verticalTapScheme, TapZoneScheme.disabled))
        assign(\.reflow, json(Key.reflow, ReflowSettings.self) ?? ReflowSettings())
        assign(\.fixed, json(Key.fixed, FixedLayoutSettings.self) ?? FixedLayoutSettings())
        let d = PencilSettings()
        var p = PencilSettings()
        p.drawsImmediately = bool(Key.pencilDrawsImmediately, d.drawsImmediately)
        p.pencilOnlyDrawing = bool(Key.pencilOnlyDrawing, d.pencilOnlyDrawing)
        p.pencilHighlightsText = bool(Key.pencilHighlightsText, d.pencilHighlightsText)
        p.defaultHighlightColor = raw(Key.pencilHighlightColor, d.defaultHighlightColor)
        p.hoverPreview = bool(Key.pencilHoverPreview, d.hoverPreview)
        assign(\.pencil, p)
        let brightness = (defaults.object(forKey: Key.readerBrightness) as? NSNumber)?.doubleValue
        assign(\.readerBrightness, brightness.flatMap { $0.isFinite ? min(max($0, 0.02), 1) : nil })
        assign(\.ttsVoiceIdentifier, defaults.string(forKey: Key.ttsVoiceIdentifier))
        assign(\.ttsRate, min(max(double(Key.ttsRate, 1.0), 0.5), 2.0))
        assign(\.ttsPitch, min(max(double(Key.ttsPitch, 1.0), 0.5), 2.0))
        assign(\.ttsTimerMinutes, min(24 * 60, max(0, int(Key.ttsTimerMinutes, 0))))
        assign(\.ttsMultilingual, bool(Key.ttsMultilingual, true))
        assign(\.translator, raw(Key.translator, TranslatorChoice.appleTranslate))
        assign(\.translatorTargetLanguage, defaults.string(forKey: Key.translatorTargetLanguage) ?? Self.defaultTargetLanguage)
        assign(\.dictionary, raw(Key.dictionary, DictionaryChoice.system))
        assign(\.webSearch, raw(Key.webSearch, WebSearchChoice.google))
        assign(\.parentalControlEnabled, bool(Key.parentalControlEnabled, false))
        assign(\.kidsModeBookID, uuid(Key.kidsModeBookID))
        assign(\.readingStatisticsEnabled, bool(Key.readingStatisticsEnabled, true))
        assign(\.lastOpenedBookID, uuid(Key.lastOpenedBookID))
        assign(\.hasSeenTapHint, bool(Key.hasSeenTapHint, false))
    }

    private func reloadFromDefaults() {
        isLoading = true
        load()
        isLoading = false
    }

    private func publishAppVersion() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        let value = "\(version) (\(build))"
        if defaults.string(forKey: Key.appVersion) != value {
            defaults.set(value, forKey: Key.appVersion)
        }
    }

    private func migrateLegacyStorage() {
        let legacyPrefix = "settings."
        let legacyKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(legacyPrefix) }
        guard !legacyKeys.isEmpty else { return }
        for key in legacyKeys {
            defaults.removeObject(forKey: key)
        }
    }

    func exportedSettings() -> Data? {
        let keys = Set(Self.registeredDefaults.keys).subtracting(Self.nonRestorableKeys).union([Key.reflow, Key.fixed, Key.libraryLayout, Key.librarySort, Key.librarySortAscending, Key.libraryFormatFilter, Key.scanExclusions, Key.ttsVoiceIdentifier, Key.readerBrightness])
        var dict: [String: Any] = [:]
        for key in keys {
            if let value = defaults.object(forKey: key) { dict[key] = value }
        }
        return try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }

    private static let nonRestorableKeys: Set<String> = [Key.parentalControlEnabled, Key.kidsModeBookID, Key.lastOpenedBookID, Key.hasSeenTapHint, Key.appVersion]

    func importSettings(_ data: Data) {
        guard let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return }
        for (key, value) in dict where !Self.nonRestorableKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
        reloadFromDefaults()
    }
}
