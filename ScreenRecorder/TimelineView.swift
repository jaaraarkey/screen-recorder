import AppKit
import SwiftUI

/// The part of the recording the timeline shows, in seconds.
struct TimelineRange: Equatable {
    var start = 0.0
    var length = 1.0

    var end: Double { start + length }

    mutating func move(to newStart: Double, duration: Double) {
        start = min(max(0, newStart), max(0, duration - length))
    }

    mutating func zoom(to newLength: Double, around time: Double, duration: Double) {
        let share = length > 0 ? min(max(0, (time - start) / length), 1) : 0.5
        length = min(max(Self.shortest(duration), newLength), duration)
        move(to: time - share * length, duration: duration)
    }

    static func shortest(_ duration: Double) -> Double { min(5, duration) }
}

/// Shows the whole recording with removed pieces dimmed.
/// Click moves the playhead, drag selects, scroll moves along, pinch zooms.
struct TimelineView: View {
    @EnvironmentObject private var editor: EditorModel
    @Binding var range: TimelineRange
    @State private var mouse = Mouse()

    /// A class, so every mouse event sees the newest state without waiting for a redraw.
    private final class Mouse {
        var drag: Drag?
    }

    private struct Drag {
        var startX: Double
        var anchor: Double
        var isMoving: Bool
    }

    private static let rulerHeight = 18.0
    private static let edgeReach = 6.0

    var body: some View {
        GeometryReader { area in
            let width = max(1, area.size.width)
            Canvas { context, size in draw(in: &context, size: size) }
                .overlay {
                    TimelineInput(
                        onDown: { down(at: $0, width: width) },
                        onDrag: { move(to: $0, width: width) },
                        onUp: { up(at: $0, width: width) },
                        onScroll: { range.move(
                            to: range.start - $0 / width * range.length,
                            duration: editor.duration
                        ) },
                        onZoom: { factor, x in
                            range.zoom(
                                to: range.length / factor,
                                around: time(at: x, width: width),
                                duration: editor.duration
                            )
                        }
                    )
                }
        }
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(TimeText.long(editor.position))
    }

    // MARK: - Mouse

    private func time(at x: Double, width: Double) -> Double {
        min(max(0, range.start + x / width * range.length), editor.duration)
    }

    private func down(at x: Double, width: Double) {
        let time = time(at: x, width: width)
        let reach = Self.edgeReach / width * range.length
        if let selection = editor.selection, abs(selection.start - time) <= reach {
            mouse.drag = Drag(startX: x, anchor: selection.end, isMoving: false)
        } else if let selection = editor.selection, abs(selection.end - time) <= reach {
            mouse.drag = Drag(startX: x, anchor: selection.start, isMoving: false)
        } else {
            mouse.drag = Drag(startX: x, anchor: time, isMoving: false)
        }
    }

    private func move(to x: Double, width: Double) {
        guard var current = mouse.drag else { return }
        if !current.isMoving {
            guard abs(x - current.startX) >= 3 else { return }
            current.isMoving = true
            mouse.drag = current
            editor.pause()
            editor.selectedCut = nil
        }
        if x < 0 || x > width {
            range.move(to: range.start + (x < 0 ? -0.03 : 0.03) * range.length, duration: editor.duration)
        }
        let time = time(at: min(max(0, x), width), width: width)
        editor.selection = TimeSpan(start: min(current.anchor, time), end: max(current.anchor, time))
        editor.seek(to: time)
    }

    private func up(at x: Double, width: Double) {
        defer { mouse.drag = nil }
        guard let drag = mouse.drag, !drag.isMoving else { return }
        let time = time(at: x, width: width)
        editor.selectedCut = editor.cuts.cut(at: time)
        if editor.selectedCut != nil {
            editor.selection = nil
        } else {
            editor.seek(to: time)
        }
    }

    // MARK: - Drawing

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard editor.duration > 0, range.length > 0 else { return }
        func x(_ time: Double) -> Double { (time - range.start) / range.length * size.width }
        func box(_ span: TimeSpan) -> CGRect? {
            let left = max(0, x(span.start))
            let right = min(size.width, x(span.end))
            guard right > 0, left < size.width else { return nil }
            return CGRect(
                x: left,
                y: Self.rulerHeight,
                width: max(1, right - left),
                height: size.height - Self.rulerHeight
            )
        }

        drawRuler(in: &context, size: size, x: x)

        for piece in editor.cuts.kept(duration: editor.duration) {
            guard let rect = box(piece) else { continue }
            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(.accentColor.opacity(0.55)))
        }
        for cut in editor.cuts.spans {
            guard let rect = box(cut) else { continue }
            let isSelected = cut == editor.selectedCut
            context.fill(Path(rect), with: .color(.gray.opacity(isSelected ? 0.45 : 0.2)))
            if isSelected {
                context.stroke(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(.primary), lineWidth: 2)
            }
        }
        if let selection = editor.selection, let rect = box(selection) {
            context.fill(Path(rect), with: .color(.yellow.opacity(0.35)))
            context.stroke(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(.yellow), lineWidth: 2)
        }

        let playhead = x(editor.position)
        if playhead >= -1, playhead <= size.width + 1 {
            let line = CGRect(x: min(max(0, playhead - 1), size.width - 2), y: 0, width: 2, height: size.height)
            context.fill(Path(line), with: .color(.red))
        }
    }

    private func drawRuler(
        in context: inout GraphicsContext,
        size: CGSize,
        x: (Double) -> Double
    ) {
        let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
        let wanted = range.length / max(1, size.width / 90)
        let step = steps.first { $0 >= wanted } ?? (wanted / 3600).rounded(.up) * 3600
        var mark = (range.start / step).rounded(.down) * step
        while mark <= range.end {
            let position = x(mark)
            if position >= 0 {
                context.fill(
                    Path(CGRect(x: position, y: Self.rulerHeight - 6, width: 1, height: 5)),
                    with: .color(.secondary)
                )
                let label = context.resolve(
                    Text(TimeText.short(mark)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                )
                let labelWidth = label.measure(in: size).width
                if position + 4 + labelWidth <= size.width {
                    context.draw(label, at: CGPoint(x: position + 4, y: 0), anchor: .topLeading)
                }
            }
            mark += step
        }
    }
}

enum TimeText {
    static func short(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }

    static func long(_ seconds: Double) -> String {
        let hundredths = Int((max(0, seconds) * 100).rounded())
        return short(Double(hundredths / 100)) + String(format: ".%02d", hundredths % 100)
    }
}

/// SwiftUI has no scroll wheel events, so one small AppKit view handles all timeline input.
private struct TimelineInput: NSViewRepresentable {
    var onDown: (Double) -> Void
    var onDrag: (Double) -> Void
    var onUp: (Double) -> Void
    var onScroll: (Double) -> Void
    var onZoom: (Double, Double) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }

    func updateNSView(_ view: InputView, context: Context) { view.actions = self }

    final class InputView: NSView {
        var actions: TimelineInput?

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) { actions?.onDown(x(event)) }

        override func mouseDragged(with event: NSEvent) { actions?.onDrag(x(event)) }

        override func mouseUp(with event: NSEvent) { actions?.onUp(x(event)) }

        override func scrollWheel(with event: NSEvent) {
            let sideways = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            let delta = sideways ? event.scrollingDeltaX : event.scrollingDeltaY
            actions?.onScroll(event.hasPreciseScrollingDeltas ? delta : delta * 20)
        }

        override func magnify(with event: NSEvent) {
            actions?.onZoom(max(0.2, 1 + event.magnification), x(event))
        }

        private func x(_ event: NSEvent) -> Double {
            convert(event.locationInWindow, from: nil).x
        }
    }
}
