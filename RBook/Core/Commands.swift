import SwiftUI
import UIKit
import Observation

struct ReaderCommandActions {
    var nextPage: () -> Void
    var previousPage: () -> Void
    var toggleContents: () -> Void
    var search: () -> Void
    var toggleBookmark: () -> Void
    var increaseFont: () -> Void
    var decreaseFont: () -> Void
    var toggleSpeech: () -> Void
    var toggleMarkup: () -> Void
    var toggleChrome: () -> Void
    var toggleDayNight: () -> Void
    var showSettings: () -> Void
    var close: () -> Void
}

struct LibraryCommandActions {
    var importBooks: () -> Void
    var addFolder: () -> Void
    var scan: () -> Void
    var setLayout: (LibraryLayout) -> Void
    var setSort: (LibrarySortOrder) -> Void
    var select: (LibrarySection) -> Void
    var showSettings: () -> Void
}

extension FocusedValues {
    @Entry var readerActions: ReaderCommandActions?
    @Entry var libraryActions: LibraryCommandActions?
}

@Observable
final class OrientationLock {
    static let shared = OrientationLock()

    var lockedMask: UIInterfaceOrientationMask?

    var supportedMask: UIInterfaceOrientationMask { lockedMask ?? .all }

    func lock(to scene: UIWindowScene?) {
        guard let scene else { return }
        let mask: UIInterfaceOrientationMask
        switch scene.effectiveGeometry.interfaceOrientation {
        case .landscapeLeft: mask = .landscapeLeft
        case .landscapeRight: mask = .landscapeRight
        case .portraitUpsideDown: mask = .portraitUpsideDown
        default: mask = .portrait
        }
        lockedMask = mask
        apply(to: scene)
    }

    func unlock(_ scene: UIWindowScene?) {
        lockedMask = nil
        apply(to: scene)
    }

    private func apply(to scene: UIWindowScene?) {
        guard let scene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: supportedMask)) { _ in }
    }
}
