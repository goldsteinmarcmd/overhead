import MetalKit
import SwiftUI

struct GlobeView: UIViewRepresentable {
    let model: AppModel
    /// Share of the screen the sheet covers.
    var coveredFraction: Double

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.isOpaque = true
        view.isMultipleTouchEnabled = true
        view.preferredFramesPerSecond = 30
        let c = context.coordinator
        c.renderer = GlobeRenderer(view: view)
        c.renderer?.onCloseUp = { [model] in model.isCloseUp = $0 }
        c.renderer?.onMagnification = { [model] in model.drawnMagnification = $0 }

        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan))
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch))
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap))
        pan.delegate = c
        pinch.delegate = c
        [pan, pinch, tap].forEach(view.addGestureRecognizer)

        view.isAccessibilityElement = true
        view.accessibilityTraits = .image
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator.renderer, let catalog = model.catalog else { return }
        renderer.setCatalog(catalog)
        if let snapshot = model.snapshot { renderer.setSnapshot(snapshot) }
        renderer.setVisible(model.visible, version: model.filterVersion)
        renderer.setSelection(model.selection)
        renderer.setPlace(model.place?.point, overhead: model.overhead)
        renderer.setMagnification(model.magnification)
        renderer.fly(model.flight)
        renderer.setLift(coveredFraction)
        view.isPaused = model.tab != .globe
        view.accessibilityLabel = "Globe with \(model.visibleCount.formatted()) satellites. Use Browse to find one by name."
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: AppModel
        var renderer: GlobeRenderer?

        init(model: AppModel) { self.model = model }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began: renderer?.stop()
            case .changed:
                renderer?.drag(by: g.translation(in: g.view))
                g.setTranslation(.zero, in: g.view)
            case .ended: renderer?.release(velocity: g.velocity(in: g.view))
            default: break
            }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            renderer?.zoom(by: g.scale)
            g.scale = 1
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            renderer?.stop()
            model.select(renderer?.satellite(near: g.location(in: g.view)))
        }

        nonisolated func gestureRecognizer(
            _ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}
