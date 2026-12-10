#if DEBUG
import SwiftUI

enum LibraryPreviewData {
    static let collections: [BookCollection] = [
        BookCollection(name: "Science Fiction", symbol: "sparkles"),
        BookCollection(name: "Work", symbol: "briefcase")
    ]

    static func books() -> [Book] {
        let samples: [(String, [String], BookFormat, Int64, String?, Double?, Double)] = [
            ("The Left Hand of Darkness", ["Ursula K. Le Guin"], .epub, 812_000, "Hainish Cycle", 6, 0.42),
            ("The Dispossessed", ["Ursula K. Le Guin"], .epub, 904_000, "Hainish Cycle", 5, 0),
            ("Foundation", ["Isaac Asimov"], .fb2, 640_000, "Foundation", 1, 0.87),
            ("Swift Concurrency Notes", [], .pdf, 1_030_000, nil, nil, 0.12),
            ("Roadside Picnic", ["Arkady Strugatsky", "Boris Strugatsky"], .mobi, 512_000, nil, nil, 1),
            ("Design Systems Handbook", ["Marco Suarez"], .pdf, 9_400_000, nil, nil, 0),
            ("War and Peace", ["Leo Tolstoy"], .epub, 2_300_000, nil, nil, 0.05),
            ("Comic Sampler", [], .cbz, 48_000_000, nil, nil, 0)
        ]
        let now = Date()
        return samples.enumerated().map { index, sample in
            let fileName = "\(sample.0).\(sample.2.fileExtensions.first ?? "bin")"
            var book = Book(
                source: .documents(relativePath: "Books/\(fileName)"),
                origin: index.isMultiple(of: 3) ? .imported : .scanned,
                fileName: fileName,
                format: sample.2,
                fileSize: sample.3,
                fileModifiedAt: now,
                fingerprint: "preview-\(index)")
            book.title = sample.0
            book.authors = sample.1
            book.series = sample.4
            book.seriesIndex = sample.5
            book.progress = sample.6
            book.addedAt = now.addingTimeInterval(Double(-index) * 86_400)
            if sample.6 > 0 && sample.6 < 1 {
                book.lastOpenedAt = now.addingTimeInterval(Double(-index) * 3_600)
                book.readingTime = Double(index + 1) * 2_700
            }
            if sample.6 >= 1 {
                book.status = .finished
                book.finishedAt = now.addingTimeInterval(-7 * 86_400)
            }
            book.isFavorite = index.isMultiple(of: 2)
            if index == 1 || index == 6 { book.status = .toRead }
            if index < 3 { book.collectionIDs = [collections[0].id] }
            if index == 3 || index == 5 { book.collectionIDs = [collections[1].id] }
            book.pageCount = 120 + index * 40
            return book
        }
    }

    static func makeStore() -> LibraryStore {
        let store = LibraryStore(settings: .shared, loadFromDisk: false)
        store.replaceAll(books: books(), collections: collections)
        return store
    }
}

#Preview("Library") {
    let store = LibraryPreviewData.makeStore()
    LibraryRootView()
        .environment(AppRouter())
        .environment(\.libraryStore, store)
}

#Preview("About Document") {
    let store = LibraryPreviewData.makeStore()
    let router = AppRouter()
    Color.clear
        .sheet(isPresented: .constant(true)) {
            if let book = store.books.first {
                AboutDocumentView(bookID: book.id)
                    .environment(router)
                    .environment(\.libraryStore, store)
                    .environment(\.librarySheetAllowsOpen, true)
            }
        }
}
#endif
