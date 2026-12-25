import Foundation

/// A piece of the original recording, in seconds.
struct TimeSpan: Codable, Equatable {
    var start: Double
    var end: Double

    var length: Double { end - start }

    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

/// The pieces removed from a recording. Always sorted and never overlapping.
/// Trimming the start or end is a cut that touches the edge.
struct CutList: Codable, Equatable {
    private(set) var spans: [TimeSpan] = []

    /// Anything shorter than about one frame is not worth keeping between two cuts.
    static let shortestPiece = 0.04

    mutating func add(_ span: TimeSpan, duration: Double) {
        let new = TimeSpan(start: max(0, span.start), end: min(duration, span.end))
        guard new.length > 0 else { return }
        var merged: [TimeSpan] = []
        for next in (spans + [new]).sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, next.start - last.end < Self.shortestPiece {
                merged[merged.count - 1].end = max(last.end, next.end)
            } else {
                merged.append(next)
            }
        }
        if let first = merged.first, first.start < Self.shortestPiece {
            merged[0].start = 0
        }
        if let last = merged.last, duration - last.end < Self.shortestPiece {
            merged[merged.count - 1].end = duration
        }
        spans = merged
    }

    mutating func restore(_ span: TimeSpan) {
        spans.removeAll { $0 == span }
    }

    func cut(at time: Double) -> TimeSpan? {
        spans.first { $0.contains(time) }
    }

    /// What is left of the recording, in order.
    func kept(duration: Double) -> [TimeSpan] {
        var pieces: [TimeSpan] = []
        var position = 0.0
        for cut in spans {
            if cut.start > position { pieces.append(TimeSpan(start: position, end: cut.start)) }
            position = cut.end
        }
        if position < duration { pieces.append(TimeSpan(start: position, end: duration)) }
        return pieces
    }

    func keptLength(duration: Double) -> Double {
        kept(duration: duration).reduce(0) { $0 + $1.length }
    }

    /// Position in the original recording to position in the edited video.
    func editedTime(fromSource time: Double) -> Double {
        time - spans.reduce(0) { $0 + max(0, min(time, $1.end) - $1.start) }
    }

    /// Position in the edited video to position in the original recording.
    func sourceTime(fromEdited time: Double, duration: Double) -> Double {
        let pieces = kept(duration: duration)
        var passed = 0.0
        for piece in pieces {
            if time < passed + piece.length { return piece.start + max(0, time - passed) }
            passed += piece.length
        }
        return pieces.last?.end ?? 0
    }
}
