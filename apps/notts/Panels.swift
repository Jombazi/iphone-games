#if os(iOS)
import SwiftUI
import UIKit

/// The editor never moves. The library slides over it from the left and stops short of the right edge.
struct NottsPanels<Library: View, Editor: View>: UIViewControllerRepresentable {
    @Binding var libraryOpen: Bool
    let onDragStart: () -> Void
    let onSettle: (Bool) -> Void
    @ViewBuilder let library: Library
    @ViewBuilder let editor: Editor

    func makeUIViewController(context: Context) -> NottsPanelsController {
        NottsPanelsController(library: AnyView(library), editor: AnyView(editor))
    }
    func updateUIViewController(_ controller: NottsPanelsController, context: Context) {
        controller.library.rootView = AnyView(library)
        controller.editor.rootView = AnyView(editor)
        controller.onDragStart = onDragStart
        controller.onSettle = { open in
            if libraryOpen != open { libraryOpen = open }
            onSettle(open)
        }
        controller.show(libraryOpen)
    }
}

final class NottsPanelsController: UIViewController, UIGestureRecognizerDelegate {
    let library: UIHostingController<AnyView>
    let editor: UIHostingController<AnyView>
    var onDragStart: () -> Void = {}
    var onSettle: (Bool) -> Void = { _ in }
    private let strip = UIView()    // catches taps on the editor beside the open library
    private let corner = UIView()   // hides the editor's last top-bar button, which the open library would cut in half
    private let edge = UIView()     // the line between the open library and the editor
    private var open = false        // where the library rests, or is heading
    private var requested = false   // where it must end up
    private var lastBinding = false // last value SwiftUI asked for
    private var heading = false
    private var start = CGPoint.zero
    private var tracking = false
    private var keyboardDismissed = false
    private var animator: UIViewPropertyAnimator?
    #if targetEnvironment(simulator)
    private let duration = ProcessInfo.processInfo.arguments.contains("-slowPanels") ? 4 : 0.35
    #else
    private let duration = 0.35
    #endif
    private var libraryWidth: CGFloat { view.bounds.width > 412 ? 382 : max(view.bounds.width - 30, 1) }

    init(library: AnyView, editor: AnyView) {
        self.library = UIHostingController(rootView: library)
        self.editor = UIHostingController(rootView: editor)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.textBackground
        view.clipsToBounds = true
        for child in [editor, library] {
            addChild(child); view.addSubview(child.view); child.didMove(toParent: self)
        }
        view.insertSubview(strip, belowSubview: library.view)
        edge.backgroundColor = Theme.border
        strip.addSubview(edge)
        corner.backgroundColor = Theme.textBackground
        strip.insertSubview(corner, belowSubview: edge)
        strip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(stripTapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); place() }

    private func place() {
        let size = view.bounds.size
        editor.view.frame = view.bounds
        strip.frame = view.bounds
        strip.isUserInteractionEnabled = open
        corner.frame = CGRect(x: libraryWidth, y: 0, width: size.width - libraryWidth, height: view.safeAreaInsets.top + 44)
        corner.alpha = open ? 1 : 0
        edge.frame = CGRect(x: open ? libraryWidth : 0, y: 0, width: 1, height: size.height)
        edge.alpha = open ? 1 : 0
        library.view.frame = CGRect(x: open ? 0 : -libraryWidth, y: 0, width: libraryWidth, height: size.height)
        library.view.accessibilityElementsHidden = !open
        editor.view.accessibilityElementsHidden = open
    }
    /// Called on every SwiftUI update, so only a real change of the binding may move the library.
    func show(_ value: Bool) {
        guard value != lastBinding else { return }
        lastBinding = value; requested = value
        if animator == nil, open != value { slide(to: value) }
    }
    @objc private func stripTapped() {
        guard animator == nil, open else { return }
        requested = false
        slide(to: false)
    }
    private func slide(to target: Bool) {
        view.endEditing(true)
        begin(to: target).startAnimation()
    }
    private func begin(to target: Bool) -> UIViewPropertyAnimator {
        let origin = open
        heading = target
        let animator = UIViewPropertyAnimator(duration: duration, dampingRatio: 0.85) {
            self.open = target
            self.place()
        }
        animator.addCompletion { position in
            let result = position == .end ? target : origin
            self.animator = nil
            self.open = result
            self.place()
            if self.requested != result { self.slide(to: self.requested); return }
            self.lastBinding = result
            self.onSettle(result)
        }
        self.animator = animator
        return animator
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let point = pan.location(in: view), velocity = pan.velocity(in: view)
        if pan.state == .began {
            start = point; tracking = true; keyboardDismissed = false
            onDragStart()
            let animator = begin(to: !open)
            animator.startAnimation(); animator.pauseAnimation()
            return
        }
        guard tracking, let animator else { return }
        let sign: CGFloat = heading ? 1 : -1
        let travel = (point.x - start.x) * sign, speed = velocity.x * sign
        let completes = speed >= 0 && (travel >= 40 || speed >= 130)
        switch pan.state {
        case .changed:
            if abs(velocity.y) > 400 || abs(point.y - start.y) > 240 { finish(false); return }
            let fraction = min(max((travel - 12) / libraryWidth, 0), 0.999)
            animator.fractionComplete = fraction
            if fraction > (heading ? 0.1 : 0.25) { dismissKeyboard() }
            if speed > 1000 { finish(completes) }
        case .ended: finish(completes)
        case .cancelled, .failed: finish(false)
        default: break
        }
    }
    private func dismissKeyboard() {
        guard !keyboardDismissed else { return }
        keyboardDismissed = true
        view.endEditing(true)
    }
    private func finish(_ completes: Bool) {
        guard let animator else { return }
        tracking = false
        if completes { dismissKeyboard() }
        requested = completes ? heading : !heading
        animator.isReversed = !completes
        animator.continueAnimation(withTimingParameters: UISpringTimingParameters(dampingRatio: 0.85),
                                   durationFactor: 1 - animator.fractionComplete)
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard animator == nil, let pan = recognizer as? UIPanGestureRecognizer else { return false }
        let speed = pan.velocity(in: view)
        if open, scrollsSideways(at: pan.location(in: view)) { return false }
        return abs(speed.x) > abs(speed.y) && abs(speed.y) <= 400 && (open ? speed.x < 0 : speed.x > 0)
    }
    /// A row of folders wider than the library scrolls; the panel leaves that drag to it.
    private func scrollsSideways(at point: CGPoint) -> Bool {
        var hit = view.hitTest(point, with: nil)
        while let current = hit, current !== view {
            if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return true }
            hit = current.superview
        }
        return false
    }
    /// Vertical scrolling waits only until this pan has seen that the drag is not sideways.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }
}
#endif
