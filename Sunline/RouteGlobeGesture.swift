import SwiftUI
import UIKit

/// The touch handling for the route-map **preview**, bridged from UIKit.
///
/// The preview must rotate the globe in **both** axes on a drag that opens horizontally,
/// yet still let a drag that opens vertically scroll the enclosing page. SwiftUI cannot
/// express that: a `DragGesture` on content inside a `ScrollView` recognises *simultaneously*
/// with the scroll's pan, so once a rotation consumes vertical movement the page scrolls too,
/// and neither `scrollDisabled` toggled mid-drag nor a `require(toFail:)` gesture dependency
/// reliably stops it (all verified). This overlay owns the arbitration in UIKit:
///
///   * A ``HorizontalFirstPanRecognizer`` fails itself the instant a drag opens more vertical
///     than horizontal, so that drag falls straight through to the ScrollView; a horizontal
///     opening lets it recognise and then it owns both axes for the rest of the drag.
///   * The enclosing scroll view's pan is told to `require(toFail:)` this one, and — the
///     load-bearing guarantee — the scroll view's `isScrollEnabled` is switched off for the
///     duration of a recognised rotation, so no vertical component can scroll the page.
///
/// Single- and double-tap live here too, so this one overlay owns every touch on the globe
/// (open full-screen / reset rotation). It sits transparently on top of the globe canvas.
struct RouteGlobeGestureOverlay: UIViewRepresentable {
    /// Cumulative drag translation (points) for each frame of a rotation. Both axes.
    var onRotate: (CGSize) -> Void
    /// A rotation drag ended (or was cancelled).
    var onRotateEnd: () -> Void
    /// A single tap — open the full-screen map.
    var onTap: () -> Void
    /// A double tap — reset the rotation.
    var onDoubleTap: () -> Void

    func makeUIView(context: Context) -> GestureHostView {
        let view = GestureHostView()
        view.backgroundColor = .clear
        // The overlay owns the globe's touches; it exposes no accessibility node of its own
        // (RouteMapView describes the globe with its own accessibility element).
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true

        let pan = HorizontalFirstPanRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        view.rotationPan = pan

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)  // a double tap must not also fire the single
        view.addGestureRecognizer(singleTap)

        return view
    }

    func updateUIView(_ uiView: GestureHostView, context: Context) {
        // Keep the coordinator's callbacks current across body re-evaluations (the closures
        // capture the latest layout radius and SwiftUI state).
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: RouteGlobeGestureOverlay
        init(parent: RouteGlobeGestureOverlay) { self.parent = parent }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let host = gesture.view as? GestureHostView
            let translation = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                // A rotation has committed (horizontal opening). Cancel and suspend the page
                // scroll for the whole drag so the vertical component rotates latitude rather
                // than scrolling. Disabling the scroll's *recogniser* (not just
                // `isScrollEnabled`, which UIScrollView latches at touch-begin) cancels an
                // in-flight scroll immediately.
                host?.scrollView?.panGestureRecognizer.isEnabled = false
            case .changed:
                parent.onRotate(CGSize(width: translation.x, height: translation.y))
            case .ended, .cancelled, .failed:
                host?.scrollView?.panGestureRecognizer.isEnabled = true
                parent.onRotateEnd()
            default:
                break
            }
        }

        @objc func handleSingleTap() { parent.onTap() }
        @objc func handleDoubleTap() { parent.onDoubleTap() }
    }
}

/// The overlay's backing view. Once it enters the window it walks up to the enclosing
/// `UIScrollView`, keeps a reference to it (so a recognised rotation can suspend its
/// scrolling), and makes its pan `require(toFail:)` the rotation pan.
final class GestureHostView: UIView {
    weak var rotationPan: UIPanGestureRecognizer?
    weak var scrollView: UIScrollView?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let rotationPan, scrollView == nil else { return }
        var ancestor = superview
        while let current = ancestor {
            if let scroll = current as? UIScrollView {
                scroll.panGestureRecognizer.require(toFail: rotationPan)
                scrollView = scroll
                break
            }
            ancestor = current.superview
        }
    }
}

/// A pan that **fails itself** the instant its opening movement is more vertical than
/// horizontal, so a vertical drag falls through to the enclosing ScrollView. A horizontal
/// opening lets it recognise, after which it owns both axes for the rest of the drag. The 6-pt
/// decision threshold matches the timeline scrub's `minimumDistance`.
///
/// The decision must happen **before** `super.touchesMoved` transitions the recogniser to
/// `.began` — once begun, `state = .failed` is a no-op and a vertical drag would rotate
/// instead of scrolling. So the delta is measured from the touch's own start location (not
/// `translation(in:)`, which relies on the base having tracked the touch) and, on a vertical
/// opening, the recogniser fails and returns before ever calling super.
final class HorizontalFirstPanRecognizer: UIPanGestureRecognizer {
    private var decided = false
    private var startLocation: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        decided = false
        startLocation = touches.first?.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if !decided, let start = startLocation, let location = touches.first?.location(in: view) {
            let dx = location.x - start.x
            let dy = location.y - start.y
            if abs(dx) + abs(dy) >= 6 {
                decided = true
                // Vertical opening → fail (before super begins) so the ScrollView scrolls. A
                // tie goes to rotation, as the timeline scrub's direction check does.
                if abs(dx) < abs(dy) {
                    state = .failed
                    return
                }
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        decided = false
        startLocation = nil
    }
}
