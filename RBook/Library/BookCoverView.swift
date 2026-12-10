import SwiftUI
import Observation
import UIKit
import ImageIO

final class LibraryCoverEntry {
    let image: UIImage
    let stamp: Date?

    init(image: UIImage, stamp: Date?) {
        self.image = image
        self.stamp = stamp
    }
}

@Observable
final class LibraryCoverCache {
    static let shared = LibraryCoverCache()

    private(set) var versions: [UUID: Int] = [:]

    @ObservationIgnored private let cache: NSCache<NSString, LibraryCoverEntry> = {
        let cache = NSCache<NSString, LibraryCoverEntry>()
        cache.totalCostLimit = 160 * 1024 * 1024
        cache.countLimit = 700
        return cache
    }()

    func version(for id: UUID) -> Int { versions[id] ?? 0 }

    func invalidate(_ id: UUID) {
        versions[id, default: 0] += 1
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)?.image
    }

    func entry(forKey key: String) -> LibraryCoverEntry? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, stamp: Date?, forKey key: String) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        cache.setObject(LibraryCoverEntry(image: image, stamp: stamp), forKey: key as NSString, cost: Int(pixels * 4))
    }

    static func key(for book: Book, version: Int, bucket: Int) -> String {
        let modified = Int(book.fileModifiedAt?.timeIntervalSince1970 ?? 0)
        return "\(book.id.uuidString)|\(book.hasCover)|\(version)|\(book.fileSize)|\(modified)|\(bucket)"
    }

    nonisolated static func bucket(for size: CGSize, scale: CGFloat) -> Int {
        let longest = max(size.width, size.height) * max(scale, 1)
        guard longest > 0 else { return 256 }
        if longest <= 256 { return 256 }
        if longest <= 512 { return 512 }
        if longest <= 768 { return 768 }
        return 0
    }

    nonisolated static func rank(of bucket: Int) -> Int {
        bucket == 0 ? Int.max : bucket
    }

    @concurrent static func coverStamp(at url: URL) async -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    @concurrent static func decodeThumbnail(at url: URL, maxPixelSize: Int) async -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func cachedImageIsCurrent(_ entry: LibraryCoverEntry, for id: UUID) async -> Bool {
        let stamp = await Self.coverStamp(at: FileLocations.cover(for: id))
        return stamp == entry.stamp
    }

    func thumbnail(for book: Book, maxPixelSize: Int) async -> UIImage? {
        guard book.hasCover else { return nil }
        let key = Self.key(for: book, version: version(for: book.id), bucket: maxPixelSize)
        if let entry = entry(forKey: key), await cachedImageIsCurrent(entry, for: book.id) {
            return entry.image
        }
        let url = FileLocations.cover(for: book.id)
        let stamp = await Self.coverStamp(at: url)
        let image = await Self.decodeThumbnail(at: url, maxPixelSize: maxPixelSize)
        if let image { store(image, stamp: stamp, forKey: key) }
        return image
    }
}

private struct LibraryLoadedCover {
    var key: String
    var image: UIImage?
}

struct BookCoverView: View {
    let book: Book
    var cornerRadius: CGFloat

    @Environment(\.libraryStore) private var store
    @Environment(\.displayScale) private var displayScale
    @State private var bucket: Int?
    @State private var loaded: LibraryLoadedCover?

    init(book: Book, cornerRadius: CGFloat = RBTheme.coverCornerRadius) {
        self.book = book
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        let cache = LibraryCoverCache.shared
        let key = bucket.map { LibraryCoverCache.key(for: book, version: cache.version(for: book.id), bucket: $0) }
        let image = resolvedImage(key: key, cache: cache)
        let scale = displayScale
        ZStack {
            if let image {
                coverImage(image)
                    .transition(.opacity)
            } else if book.hasCover && (key == nil || loaded?.key != key) {
                loadingPlate
            } else {
                placeholder
            }
        }
        .onGeometryChange(for: Int.self) { proxy in
            LibraryCoverCache.bucket(for: proxy.size, scale: scale)
        } action: { newValue in
            guard let current = bucket else {
                bucket = newValue
                return
            }
            if LibraryCoverCache.rank(of: newValue) > LibraryCoverCache.rank(of: current) {
                bucket = newValue
            }
        }
        .task(id: key) {
            await load(key: key)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Cover of \(book.title)"))
        .accessibilityAddTraits(.isImage)
    }

    private func resolvedImage(key: String?, cache: LibraryCoverCache) -> UIImage? {
        guard book.hasCover, let key else { return nil }
        if let loaded, loaded.key == key { return loaded.image }
        return cache.image(forKey: key)
    }

    private func coverImage(_ image: UIImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Image(uiImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .clipShape(shape)
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.16), location: 0),
                        .init(color: .black.opacity(0.08), location: 0.035),
                        .init(color: .clear, location: 0.09)
                    ],
                    startPoint: .leading, endPoint: .trailing)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)
    }

    private var placeholder: some View {
        BookCoverPlaceholder(title: book.title, author: book.displayAuthors, format: book.format)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)
    }

    private var loadingPlate: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.14))
            .aspectRatio(0.68, contentMode: .fit)
    }

    private func load(key: String?) async {
        guard let key, let bucket else { return }
        guard book.hasCover else {
            loaded = LibraryLoadedCover(key: key, image: nil)
            return
        }
        let cache = LibraryCoverCache.shared
        if let entry = cache.entry(forKey: key) {
            if loaded?.key != key {
                loaded = LibraryLoadedCover(key: key, image: entry.image)
            }
            if await cache.cachedImageIsCurrent(entry, for: book.id) { return }
            guard !Task.isCancelled else { return }
        }
        let url = FileLocations.cover(for: book.id)
        let stamp = await LibraryCoverCache.coverStamp(at: url)
        let image: UIImage?
        if bucket == 0 {
            image = await store.loadCover(for: book.id)
        } else {
            image = await LibraryCoverCache.decodeThumbnail(at: url, maxPixelSize: bucket)
        }
        guard !Task.isCancelled else { return }
        if let image { cache.store(image, stamp: stamp, forKey: key) }
        withAnimation(.easeOut(duration: 0.2)) {
            loaded = LibraryLoadedCover(key: key, image: image)
        }
    }
}

struct LibraryCoverBackdrop: View {
    let book: Book
    @State private var image: UIImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LibraryPalette.gradient(for: book.title)
                .opacity(0.55)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 48, opaque: true)
                    .saturation(1.35)
                    .opacity(colorScheme == .dark ? 0.7 : 0.6)
                    .transition(.opacity)
            }
        }
        .clipped()
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.85), location: 0.45),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .backgroundExtensionEffect()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: LibraryCoverCache.key(for: book, version: LibraryCoverCache.shared.version(for: book.id), bucket: 256)) {
            let loaded = await LibraryCoverCache.shared.thumbnail(for: book, maxPixelSize: 256)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { image = loaded }
        }
    }
}
