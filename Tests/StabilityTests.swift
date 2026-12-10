import XCTest
import UIKit
import PDFKit
import PencilKit
import WebKit
@testable import RBook

@MainActor
final class StabilityTests: XCTestCase {
    private func assertTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(value, file: file, line: line)
    }

    private func assertNil(_ value: Any?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(value, file: file, line: line)
    }

    private func assertNotNil(_ value: Any?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(value, file: file, line: line)
    }

    func testLibraryWritesKeepTheNewestSnapshot() async throws {
        let url = TestBooks.directory().appendingPathComponent("library.json")
        let store = LibraryStore(loadFromDisk: false, persistenceURL: url)
        var book = TestBooks.book(format: .txt)
        book.summary = String(repeating: "large initial snapshot ", count: 100_000)
        store.replaceAll(books: [book])
        store.saveNow()
        store.update(book.id) { $0.summary = nil }
        for page in 0..<100 {
            store.savePosition(book.id, locator: ReaderLocator(index: page, offset: 0, progression: Double(page) / 100), pageCount: 100)
            store.saveNow()
        }
        await TestBooks.drain(BackgroundPersistence.queue)
        let snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: Data(contentsOf: url))
        XCTAssertEqual(snapshot.books.first?.position?.index, 99)
        XCTAssertEqual(snapshot.books.first?.progress, 0.99)
        XCTAssertNil(snapshot.books.first?.summary)
        let revision = store.revision
        store.savePosition(book.id, locator: ReaderLocator(index: 99, offset: 0, progression: 0.99), pageCount: 100)
        XCTAssertEqual(store.revision, revision)
        store.savePosition(book.id, locator: ReaderLocator(index: 0, offset: .nan, progression: .infinity))
        XCTAssertEqual(store.book(id: book.id)?.position?.index, 99)
    }

    func testBookIndexSurvivesEditsAndReplacement() {
        let store = LibraryStore(loadFromDisk: false, persistenceURL: TestBooks.directory().appendingPathComponent("index.json"))
        let books = (0..<1000).map { _ in TestBooks.book(format: .txt) }
        store.replaceAll(books: books)
        for book in books {
            store.update(book.id) { $0.title = "Updated" }
            XCTAssertEqual(store.book(id: book.id)?.title, "Updated")
        }
        let replacement = UUID()
        store.update(books[0].id) { $0.id = replacement }
        XCTAssertNil(store.book(id: books[0].id))
        XCTAssertEqual(store.book(id: replacement)?.id, replacement)
        store.replaceAll(books: Array(books.reversed()))
        XCTAssertEqual(store.book(id: books[900].id)?.id, books[900].id)
    }

    func testPDFCancellationAndReleaseNeverWaitForRendering() async throws {
        let url = try TestBooks.pdf()
        let worker = PDFReaderDocumentWorker(url: url)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = worker.withDocument { _ -> Bool? in
                started.signal()
                Thread.sleep(forTimeInterval: 0.5)
                return true
            }
            finished.signal()
        }
        assertTrue(await TestBooks.wait(started))
        let start = CACurrentMediaTime()
        worker.releaseDocument()
        worker.setPassword(nil)
        let token = worker.nextSearchToken()
        XCTAssertTrue(worker.isCurrentSearch(token))
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.12)
        assertTrue(await TestBooks.wait(finished))
        let matches = await worker.search("stability", token: token, maxResults: 20)
        XCTAssertFalse(matches.isEmpty)
    }

    func testClosingPDFWhileWorkerIsBusyRemainsResponsive() async throws {
        let host = TestReaderHost()
        let url = try TestBooks.pdf()
        let engine = PDFReaderEngine(url: url, book: TestBooks.book(format: .pdf), host: host, appearance: host.appearance)
        assertTrue(await TestBooks.until { engine.phase == .ready })
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let worker = engine.controller.renderWorker
        DispatchQueue.global(qos: .userInitiated).async {
            _ = worker.withDocument { _ -> Bool? in
                started.signal()
                Thread.sleep(forTimeInterval: 0.5)
                return true
            }
            finished.signal()
        }
        assertTrue(await TestBooks.wait(started))
        let start = CACurrentMediaTime()
        engine.prepareForClose()
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.15)
        XCTAssertNil(engine.controller.pdfView.document)
        assertTrue(await TestBooks.wait(finished))
    }

    func testPDFDrawingsMergePendingStrokesBeforeSaving() async throws {
        let id = UUID()
        let url = FileLocations.pageDrawingURL(bookID: id, pageIndex: 0)
        try TestBooks.drawing(y: 20).dataRepresentation().write(to: url)
        let store = PDFReaderDrawingStore(bookID: id)
        store.update(TestBooks.drawing(y: 40), for: 0)
        store.saveDirty()
        assertTrue(await TestBooks.until {
            guard let data = try? Data(contentsOf: url), let drawing = try? PKDrawing(data: data) else { return false }
            return drawing.strokes.count == 2
        })
        let drawing = await store.drawing(for: 0)
        XCTAssertEqual(drawing?.strokes.count, 2)
    }

    func testReflowCloseDoesNotWaitForQueuedInkWrites() async {
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        ReflowInkFiles.queue.async {
            started.signal()
            Thread.sleep(forTimeInterval: 0.5)
            finished.signal()
        }
        assertTrue(await TestBooks.wait(started))
        let ink = ReflowInkController(bookID: UUID(), pencil: PencilSettings(), inkStyle: .light)
        let start = CACurrentMediaTime()
        ink.invalidate()
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.12)
        assertTrue(await TestBooks.wait(finished))
    }

    func testReflowReturnsFromBackgroundAndKeepsItsLocation() async throws {
        let (engine, host, window) = try await TestBooks.liveReflow()
        defer { engine.prepareForClose(); window.isHidden = true; _ = host }
        engine.go(to: ReaderLocator(index: 1, offset: 0, textOffset: 200, progression: 0.4), animated: false)
        assertTrue(await TestBooks.until { engine.isLoaded && engine.status.locator.index == 1 })
        for _ in 0..<8 {
            engine.setSceneActive(false)
            XCTAssertFalse(engine.paginator?.isRunning ?? false)
            XCTAssertTrue(engine.javaScriptRequests.isEmpty)
            engine.setSceneActive(true)
            assertTrue(await TestBooks.until {
                engine.isLoaded && engine.recoveryTask?.isCancelled != true && engine.javaScriptRequests.isEmpty
            })
            let state = await engine.js("return RB.state()")
            XCTAssertEqual(state?["ok"] as? Bool, true)
            XCTAssertEqual(engine.status.locator.index, 1)
        }
        let original = engine.status.locator
        engine.webContentProcessDidTerminate(role: .main)
        assertTrue(await TestBooks.until { engine.isLoaded && engine.status.locator.index == original.index })
        assertNotNil(await engine.js("return RB.state()"))
    }

    func testWebKitRequestsFinishOnCancellationAndClose() async throws {
        let (engine, host, window) = try await TestBooks.liveReflow()
        defer { engine.prepareForClose(); window.isHidden = true; _ = host }
        let pending = Task { await engine.js("return new Promise(() => {})") }
        assertTrue(await TestBooks.until { !engine.javaScriptRequests.isEmpty })
        let start = CACurrentMediaTime()
        pending.cancel()
        let value = await pending.value
        XCTAssertNil(value)
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.2)
        let closing = Task { await engine.js("return new Promise(() => {})") }
        assertTrue(await TestBooks.until { !engine.javaScriptRequests.isEmpty })
        engine.prepareForClose()
        assertNil(await closing.value)
        XCTAssertTrue(engine.javaScriptRequests.isEmpty)
    }

    func testWebKitUnresponsiveRequestHasADeadline() async throws {
        let (engine, host, window) = try await TestBooks.liveReflow()
        defer { engine.prepareForClose(); window.isHidden = true; _ = host }
        let start = CACurrentMediaTime()
        let value = await engine.js("return new Promise(() => {})")
        XCTAssertNil(value)
        XCTAssertLessThan(CACurrentMediaTime() - start, 6.5)
        XCTAssertTrue(engine.javaScriptRequests.isEmpty)
    }

    func testWebKitRejectsStaleStateAndUnsafeNumbers() async throws {
        let (engine, host, window) = try await TestBooks.liveReflow()
        defer { engine.prepareForClose(); window.isHidden = true; _ = host }
        let old = engine.status
        engine.receive(["type": "layout", "gen": engine.loadGeneration - 1, "page": 999, "pages": 1000], role: .main)
        XCTAssertEqual(engine.status, old)
        XCTAssertNil(ReflowReaderEngine.int(NSNumber(value: Double.greatestFiniteMagnitude)))
        XCTAssertNil(ReflowReaderEngine.int(NSNumber(value: Double.nan)))
        XCTAssertNil(ReflowReaderEngine.double(Double.infinity))
        engine.setSceneActive(false)
        engine.applyState(["page": 999, "pages": 1000])
        XCTAssertEqual(engine.status, old)
    }

    func testZipRejectsOversizedAndTruncatedEntries() throws {
        let data = TestBooks.zip([("hello.txt", Data("hello".utf8))])
        let archive = try ZipArchive(data: data)
        XCTAssertEqual(try archive.extract(XCTUnwrap(archive.entries.first)), Data("hello".utf8))
        let bad = ZipArchive.Entry(path: "huge", method: 0, flags: 0, crc32: 0, compressedSize: .max, uncompressedSize: .max, localHeaderOffset: .max)
        XCTAssertThrowsError(try archive.extract(bad))
        XCTAssertThrowsError(try ZipArchive.inflate(Data([0xCB, 0x48, 0xCD]), expectedSize: 5))
        XCTAssertThrowsError(try ZipArchive.inflate(Data([0]), expectedSize: Int.max))
        for cut in [1, 4, 10, 21] {
            XCTAssertThrowsError(try ZipArchive(data: data.dropLast(cut)))
        }
        XCTAssertEqual(readUInt64(data, Int.max), 0)
        XCTAssertEqual(readUInt32(data, Int.max), 0)
        XCTAssertEqual(readUInt16(data, Int.max), 0)
        XCTAssertEqual(try ZipArchive.inflate(Data([0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x07, 0x00]), expectedSize: 5), Data("hello".utf8))
    }

    func testImageSizingRejectsInvalidAndExcessiveDimensions() {
        let pipeline = ImagePagesPipeline(loader: TestImageLoader())
        defer { pipeline.invalidate() }
        for size in [CGSize(width: CGFloat.nan, height: 10), CGSize(width: CGFloat.infinity, height: 10), CGSize(width: 1e300, height: 10)] {
            let needed = pipeline.neededLongSide(fullPixelSize: size, naturalLongSide: nil)
            XCTAssertGreaterThan(needed, 0)
            XCTAssertLessThanOrEqual(needed, 16384)
        }
        let geometry = ImagePagesGeometry(pageCount: 1, cropEnabled: false)
        XCTAssertFalse(geometry.setSize(CGSize(width: CGFloat.infinity, height: 10), for: 0, isNatural: true))
        XCTAssertFalse(geometry.setSize(CGSize(width: 1e300, height: 10), for: 0, isNatural: true))
    }

    func testInvalidStoredSettingsDoNotReachTheReader() {
        let suite = "RBook.Stability.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Double.nan, forKey: AppSettings.Key.readerBrightness)
        defaults.set(Double.infinity, forKey: AppSettings.Key.ttsRate)
        defaults.set(Int.max, forKey: AppSettings.Key.ttsTimerMinutes)
        let settings = AppSettings(defaults: defaults)
        XCTAssertNil(settings.readerBrightness)
        XCTAssertEqual(settings.ttsRate, 1)
        XCTAssertEqual(settings.ttsTimerMinutes, 1440)
    }

    func testScanDistinguishesUnavailableFoldersFromDeletedBooks() async throws {
        let suite = "RBook.Scan.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.scanScope = .selectedFolders
        let folder = TestBooks.directory()
        let file = folder.appendingPathComponent("scan.txt")
        try Data("Book text for scanning.".utf8).write(to: file)
        let store = LibraryStore(settings: settings, loadFromDisk: false, persistenceURL: TestBooks.directory().appendingPathComponent("scan.json"))
        store.addScanFolder(folder)
        XCTAssertEqual(store.scanFolders.count, 1)
        await store.scan()
        XCTAssertEqual(store.books.count, 1)
        XCTAssertFalse(try XCTUnwrap(store.books.first).isMissing)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        await store.scan()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertFalse(try XCTUnwrap(store.books.first).isMissing)
        try FileManager.default.removeItem(at: file)
        await store.scan()
        XCTAssertTrue(try XCTUnwrap(store.books.first).isMissing)
    }

    func testManualBackupPreservesReadingData() async throws {
        let store = LibraryStore(loadFromDisk: false, persistenceURL: TestBooks.directory().appendingPathComponent("backup-library.json"))
        let book = TestBooks.book(format: .epub)
        store.replaceAll(books: [book])
        store.savePosition(book.id, locator: ReaderLocator(index: 4, offset: 0.5, progression: 0.7))
        let url = try await store.createBackup(isAuto: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let restored = try store.readBackup(at: url)
        XCTAssertEqual(restored.snapshot.books.first?.position?.index, 4)
        XCTAssertEqual(restored.snapshot.books.first?.progress, 0.7)
    }

    func testPDFSingleColumnModeCanBeRebuiltAndReopened() async throws {
        let settings = AppSettings.shared
        let original = settings.fixed
        let url = try TestBooks.pdf()
        let imported = await LibraryStore.shared.importFiles([url])
        let id = try XCTUnwrap(imported.first)
        let session = ReaderSession(bookID: id)
        defer {
            session.close()
            settings.fixed = original
            LibraryStore.shared.moveToTrash([id])
        }
        settings.fixed.singleColumnMode = true
        session.start()
        assertTrue(await TestBooks.until { session.phase == .ready && session.renderer == .reflowable })
        settings.fixed.singleColumnMode = false
        session.appearanceDidChange(settings.readerAppearance)
        assertTrue(await TestBooks.until { session.phase == .ready && session.renderer == .pdf })
        settings.fixed.singleColumnMode = true
        session.appearanceDidChange(settings.readerAppearance)
        session.close()
        session.viewDidAppear()
        assertTrue(await TestBooks.until { session.phase == .ready && session.renderer == .reflowable })
    }

    func testOfficeFormatsHaveRegisteredDocumentTypes() throws {
        let declarations = try XCTUnwrap(Bundle.main.infoDictionary?["UTImportedTypeDeclarations"] as? [[String: Any]])
        let identifiers = Set(declarations.compactMap { $0["UTTypeIdentifier"] as? String })
        for identifier in ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "org.oasis-open.opendocument.text"] {
            XCTAssertTrue(identifiers.contains(identifier))
        }
    }

    func testPathsAndResourceRangesRespectTheirBoundaries() {
        let root = URL(fileURLWithPath: "/tmp/RBook-tests/books")
        XCTAssertNil(FileLocations.relativePath(of: URL(fileURLWithPath: "/tmp/RBook-tests/books-other/a.epub"), inside: root))
        XCTAssertEqual(FileLocations.relativePath(of: root.appendingPathComponent("a.epub"), inside: root), "a.epub")
        XCTAssertNil(ReflowResourceLoader.parseRange("bytes=-2-8", length: 20))
        XCTAssertEqual(ReflowResourceLoader.parseRange("bytes=3-8", length: 20), 3..<9)
        XCTAssertEqual(ReflowResourceLoader.parseRange("bytes=-3", length: 20), 17..<20)
    }

    func testSupportedDocumentParsersOpenGeneratedBooks() async throws {
        for (format, url) in try TestBooks.corpus() {
            let document = try await DocumentLoader.openAsync(url: url, format: format)
            switch document {
            case .reflowable(let text):
                XCTAssertFalse(text.chapters.isEmpty, format.rawValue)
                XCTAssertNotNil(text.chapterHTML(0), format.rawValue)
            case .imagePages(let images):
                XCTAssertGreaterThan(images.pageCount, 0, format.rawValue)
                if format != .djvu { XCTAssertNotNil(images.loader.image(at: 0, maxPixelSize: 320), format.rawValue) }
            case .pdf(let pdf):
                XCTAssertNotNil(PDFDocument(url: pdf))
            case .quickLook:
                break
            }
        }
    }

    func testZZPrepareBooksForLifecycleUITests() async throws {
        let settings = AppSettings.shared
        settings.hasSeenTapHint = true
        settings.openLastBookOnLaunch = false
        settings.kidsModeBookID = nil
        settings.fixed.singleColumnMode = false
        for (format, url) in try TestBooks.corpus() where [.epub, .pdf, .cbz].contains(format) {
            let ids = await LibraryStore.shared.importFiles([url])
            let id = try XCTUnwrap(ids.first)
            LibraryStore.shared.update(id) { $0.title = "Regression \(format.rawValue.uppercased())" }
            LibraryStore.shared.markOpened(id)
        }
        LibraryStore.shared.saveNow()
        await TestBooks.drain(BackgroundPersistence.queue)
    }
}

@MainActor
final class TestReaderHost: ReaderHost {
    let bookID = UUID()
    var appearance = ReaderAppearance(reflow: ReflowSettings(), fixed: FixedLayoutSettings(), pencil: PencilSettings(), pageAnimation: false)
    var annotations: [Annotation] = []
    var bookmarks: [Bookmark] = []
    var status = ReaderStatus()
    func readerDidTap(at location: CGPoint, in size: CGSize) {}
    func readerStatusDidChange(_ status: ReaderStatus) { self.status = status }
    func readerDidCreateAnnotation(_ annotation: Annotation) {}
    func readerDidSelectAnnotation(_ id: UUID, sourceRect: CGRect?) {}
    func readerDidRequest(_ action: TextAction, for selection: TextSelection) {}
    func readerDidRequestOpenURL(_ url: URL) {}
    func readerMarkupStateDidChange(isActive: Bool) {}
}
