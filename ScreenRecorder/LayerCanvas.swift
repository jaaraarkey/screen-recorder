import AppKit
import AVFoundation
import SwiftUI

/// Lies over the preview: click a picture to select it, drag it to move, drag a corner to resize.
struct LayerCanvas: NSViewRepresentable {
    @ObservedObject var editor: EditorModel

    func makeNSView(context: Context) -> CanvasView { CanvasView(editor: editor) }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.needsDisplay = true
        view.setAccessibilityLabel("Pictures on the video")
    }

    final class CanvasView: NSView {
        private enum Drag {
            /// Distance from the mouse to the middle of the picture, as a share of the video.
            case move(UUID, dx: Double, dy: Double)
            /// The opposite corner, in view points, stays where it is.
            case resize(UUID, fixed: CGPoint, right: Double, down: Double)
        }

        private let editor: EditorModel
        private var drag: Drag?
        private var downAt = CGPoint.zero
        private var isMoving = false

        private static let handle = 10.0
        private static let reach = 9.0

        init(editor: EditorModel) {
            self.editor = editor
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // Top left corner is zero, the same as in the layers.
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// Where the video is drawn inside the preview.
        private var screen: CGRect {
            guard editor.videoSize.width > 0, editor.videoSize.height > 0 else { return .zero }
            return AVMakeRect(aspectRatio: editor.videoSize, insideRect: bounds)
        }

        private func box(of layer: PictureLayer) -> CGRect {
            layer.rect(in: screen.size).offsetBy(dx: screen.minX, dy: screen.minY)
        }

        private var selected: PictureLayer? {
            editor.visibleLayers.first { $0.id == editor.selectedLayer }
        }

        private static func corners(_ rect: CGRect) -> [(point: CGPoint, right: Double, down: Double)] {
            [
                (CGPoint(x: rect.minX, y: rect.minY), -1, -1),
                (CGPoint(x: rect.maxX, y: rect.minY), 1, -1),
                (CGPoint(x: rect.minX, y: rect.maxY), -1, 1),
                (CGPoint(x: rect.maxX, y: rect.maxY), 1, 1)
            ]
        }

        override func mouseDown(with event: NSEvent) {
            // Ends typing in a time field, so the editor's keys work again.
            window?.makeFirstResponder(nil)
            let point = convert(event.locationInWindow, from: nil)
            downAt = point
            isMoving = false
            drag = nil
            guard editor.voice == .idle, screen.width > 0 else { return }

            if let layer = selected {
                let rect = box(of: layer)
                if let corner = Self.corners(rect).first(where: {
                    abs($0.point.x - point.x) <= Self.reach && abs($0.point.y - point.y) <= Self.reach
                }) {
                    let fixed = CGPoint(
                        x: corner.right > 0 ? rect.minX : rect.maxX,
                        y: corner.down > 0 ? rect.minY : rect.maxY
                    )
                    drag = .resize(layer.id, fixed: fixed, right: corner.right, down: corner.down)
                    return
                }
            }
            // The front picture is the last one.
            guard let layer = editor.visibleLayers.last(where: { box(of: $0).contains(point) }) else {
                editor.selectedLayer = nil
                return
            }
            editor.select(layer: layer.id)
            drag = .move(
                layer.id,
                dx: layer.centerX - (point.x - screen.minX) / screen.width,
                dy: layer.centerY - (point.y - screen.minY) / screen.height
            )
        }

        override func mouseDragged(with event: NSEvent) {
            guard let drag else { return }
            let point = convert(event.locationInWindow, from: nil)
            if !isMoving {
                guard hypot(point.x - downAt.x, point.y - downAt.y) >= 3 else { return }
                isMoving = true
                editor.pause()
            }
            switch drag {
            case .move(let id, let dx, let dy):
                editor.dragLayer(id, center: CGPoint(
                    x: (point.x - screen.minX) / screen.width + dx,
                    y: (point.y - screen.minY) / screen.height + dy
                ))
            case .resize(let id, let fixed, let right, let down):
                guard let layer = editor.layers.first(where: { $0.id == id }) else { return }
                // The proportions stay, so the larger of the two movements decides.
                let across = (point.x - fixed.x) * right
                let along = (point.y - fixed.y) * down * layer.aspect
                let limits = PictureLayer.widths
                let width = min(max(limits.lowerBound, max(across, along) / screen.width), limits.upperBound)
                let points = width * screen.width
                editor.dragLayer(id, center: CGPoint(
                    x: (fixed.x + right * points / 2 - screen.minX) / screen.width,
                    y: (fixed.y + down * points / layer.aspect / 2 - screen.minY) / screen.height
                ), width: width)
            }
        }

        override func mouseUp(with event: NSEvent) {
            if isMoving { editor.endDrag() }
            drag = nil
            isMoving = false
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let layer = selected, editor.voice == .idle else { return }
            NSBezierPath(rect: bounds).addClip()
            let rect = box(of: layer)
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 3
            NSColor.black.withAlphaComponent(0.5).setStroke()
            outline.stroke()
            outline.lineWidth = 1.5
            NSColor.controlAccentColor.setStroke()
            outline.stroke()
            for corner in Self.corners(rect) {
                let knob = NSBezierPath(ovalIn: CGRect(
                    x: corner.point.x - Self.handle / 2,
                    y: corner.point.y - Self.handle / 2,
                    width: Self.handle,
                    height: Self.handle
                ))
                NSColor.white.setFill()
                knob.fill()
                NSColor.controlAccentColor.setStroke()
                knob.lineWidth = 1.5
                knob.stroke()
            }
        }
    }
}
