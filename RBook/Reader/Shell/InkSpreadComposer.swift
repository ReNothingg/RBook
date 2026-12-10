import UIKit
import PencilKit

struct InkSpreadPart: Equatable {
    var page: Int
    var transform: CGAffineTransform
    var territory: CGRect

    func isClose(to other: InkSpreadPart) -> Bool {
        page == other.page && InkSpreadComposer.isClose(transform, other.transform) && InkSpreadComposer.isClose(territory, other.territory)
    }
}

enum InkSpreadComposer {
    static let reach: CGFloat = 100_000

    static func parts(pages: [(page: Int, frame: CGRect, transform: CGAffineTransform)]) -> [InkSpreadPart] {
        let ordered = pages.sorted { $0.frame.midX < $1.frame.midX }
        var result: [InkSpreadPart] = []
        for (i, item) in ordered.enumerated() {
            let left = i == 0 ? -reach : (ordered[i - 1].frame.maxX + item.frame.minX) / 2
            let right = i == ordered.count - 1 ? reach : (item.frame.maxX + ordered[i + 1].frame.minX) / 2
            let territory = CGRect(x: left, y: -reach, width: max(0, right - left), height: reach * 2)
            result.append(InkSpreadPart(page: item.page, transform: item.transform, territory: territory))
        }
        return result
    }

    static func compose(_ drawings: [Int: PKDrawing], parts: [InkSpreadPart]) -> PKDrawing {
        var strokes: [PKStroke] = []
        var owners: [Int] = []
        var candidates: [String: [Int]] = [:]
        for part in parts {
            guard let drawing = drawings[part.page] else { continue }
            for original in drawing.strokes {
                var stroke = original
                stroke.transform = stroke.transform.concatenating(part.transform)
                guard stroke.mask != nil else {
                    strokes.append(stroke)
                    owners.append(part.page)
                    continue
                }
                let key = twinKey(stroke)
                if let index = candidates[key]?.first(where: { owners[$0] != part.page && isClose(strokes[$0].transform, stroke.transform) }) {
                    strokes[index] = merged(strokes[index], with: stroke)
                    candidates[key]?.removeAll { $0 == index }
                } else {
                    candidates[key, default: []].append(strokes.count)
                    strokes.append(stroke)
                    owners.append(part.page)
                }
            }
        }
        return PKDrawing(strokes: strokes)
    }

    static func decompose(_ drawing: PKDrawing, parts: [InkSpreadPart]) -> [Int: PKDrawing] {
        var buckets: [Int: [PKStroke]] = [:]
        for part in parts { buckets[part.page] = [] }
        guard !parts.isEmpty else { return [:] }
        for stroke in drawing.strokes {
            let bounds = stroke.renderBounds
            let hits = parts.filter { $0.territory.intersects(bounds) }
            if hits.count > 1 {
                for part in hits {
                    guard var piece = clipped(stroke, to: part.territory) else { continue }
                    piece.transform = piece.transform.concatenating(part.transform.inverted())
                    buckets[part.page, default: []].append(piece)
                }
            } else {
                let part = hits.first ?? nearest(to: bounds, in: parts)
                var piece = stroke
                piece.transform = piece.transform.concatenating(part.transform.inverted())
                buckets[part.page, default: []].append(piece)
            }
        }
        return buckets.mapValues { PKDrawing(strokes: $0) }
    }

    static func isClose(_ a: CGAffineTransform, _ b: CGAffineTransform) -> Bool {
        let scale = max(abs(a.a) + abs(a.b) + abs(a.c) + abs(a.d), 0.0001)
        let linear = abs(a.a - b.a) + abs(a.b - b.b) + abs(a.c - b.c) + abs(a.d - b.d)
        return linear <= scale * 0.0005 && abs(a.tx - b.tx) <= 0.25 && abs(a.ty - b.ty) <= 0.25
    }

    static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 0.25 && abs(a.minY - b.minY) <= 0.25 && abs(a.width - b.width) <= 0.25 && abs(a.height - b.height) <= 0.25
    }

    static func isClose(_ a: [InkSpreadPart], _ b: [InkSpreadPart]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.isClose(to: $1) }
    }

    private static func twinKey(_ stroke: PKStroke) -> String {
        let path = stroke.path
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        stroke.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return "\(path.creationDate.timeIntervalSinceReferenceDate)|\(path.count)|\(stroke.ink.inkType.rawValue)|\(stroke.randomSeed)|\(red),\(green),\(blue),\(alpha)"
    }

    private static func localPath(of rect: CGRect, for stroke: PKStroke) -> CGPath {
        var inverse = stroke.transform.inverted()
        return CGPath(rect: rect, transform: &inverse)
    }

    private static func clipped(_ stroke: PKStroke, to territory: CGRect) -> PKStroke? {
        let region = localPath(of: territory, for: stroke)
        let mask = stroke.mask.map { $0.cgPath.intersection(region) } ?? region
        let box = mask.boundingBoxOfPath
        guard !box.isNull, box.width > 0, box.height > 0 else { return nil }
        var piece = stroke
        piece.mask = UIBezierPath(cgPath: mask)
        return piece
    }

    private static func merged(_ base: PKStroke, with twin: PKStroke) -> PKStroke {
        var result = base
        guard let first = base.mask, let second = twin.mask else {
            result.mask = nil
            return result
        }
        let union = first.cgPath.union(second.cgPath)
        let everything = localPath(of: CGRect(x: -reach, y: -reach, width: reach * 2, height: reach * 2), for: base)
        let uncovered = everything.subtracting(union).boundingBoxOfPath
        let covered = uncovered.isNull || uncovered.width * uncovered.height < 0.01
        result.mask = covered ? nil : UIBezierPath(cgPath: union)
        return result
    }

    private static func nearest(to bounds: CGRect, in parts: [InkSpreadPart]) -> InkSpreadPart {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        return parts.min { distance(center, $0.territory) < distance(center, $1.territory) } ?? parts[0]
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
