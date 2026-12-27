#if os(iOS)
import SwiftUI
import UIKit

/// The library and the editor sit side by side at full width. One animator moves both, and the finger scrubs it.
struct NottsPanels<Library: View, Editor: View>: UIViewControllerRepresentable {
    @Binding var libraryOpen: Bool
    let onDragStart: () -> Void
    /// Library open, and whether an abandoned swipe closed a keyboard that should come back.
    let onSettle: (Bool, Bool) -> Void
    @ViewBuilder let library: Library
    @ViewBuilder let editor: Editor

    func makeUIViewController(context: Context) -> NottsPanelsController {
        NottsPanelsController(library: AnyView(library), editor: AnyView(editor))
    }
    func updateUIViewController(_ controller: NottsPanelsController, context: Context) {
        controller.library.rootView = AnyView(library)
        controller.editor.rootView = AnyView(editor)
        controller.onDragStart = onDragStart
        controller.onSettle = { open, keyboard in
            if libraryOpen != open { libraryOpen = open }
            onSettle(open, keyboard)
        }
        controller.show(libraryOpen)
    }
}

final class NottsPanelsController: UIViewController, UIGestureRecognizerDelegate {
    let library: UIHostingController<AnyView>
    let editor: UIHostingController<AnyView>
    var onDragStart: () -> Void = {}
    var onSettle: (Bool, Bool) -> Void = { _, _ in }
    private var open = false        // where the panels rest, or are heading
    private var requested = false   // where they must end up
    private var lastBinding = false // last value SwiftUI asked for
    private var heading = false
    private var startX: CGFloat = 0
    private var animator: UIViewPropertyAnimator?

    init(library: AnyView, editor: AnyView) {
        self.library = UIHostingController(rootView: library)
        self.editor = UIHostingController(rootView: editor)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.clipsToBounds = true
        for child in [library, editor] {
            addChild(child); view.addSubview(child.view); child.didMove(toParent: self)
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); place() }

    private func place() {
        let size = view.bounds.size
        for (panel, x) in [(library.view!, open ? 0 : -size.width), (editor.view!, open ? size.width : 0)] {
            panel.bounds = CGRect(origin: .zero, size: size)
            panel.center = CGPoint(x: x + size.width / 2, y: size.height / 2)
        }
        library.view.accessibilityElementsHidden = !open
        editor.view.accessibilityElementsHidden = open
    }
    /// Called on every SwiftUI update, so only a real change of the binding may move the panels.
    func show(_ value: Bool) {
        guard value != lastBinding else { return }
        lastBinding = value; requested = value
        if animator == nil, open != value { begin(to: value).startAnimation() }
    }
    private func begin(to target: Bool) -> UIViewPropertyAnimator {
        let origin = open
        let wasEditing = !origin && Self.holdsFirstResponder(editor.view)
        heading = target
        let animator = UIViewPropertyAnimator(duration: 0.35, dampingRatio: 0.85) {
            self.open = target
            self.place()
            self.view.endEditing(true)
        }
        animator.addCompletion { position in
            let result = position == .end ? target : origin
            self.animator = nil
            self.open = result
            self.place()
            if self.requested != result { self.begin(to: self.requested).startAnimation(); return }
            self.lastBinding = result
            self.onSettle(result, wasEditing && !result)
        }
        self.animator = animator
        return animator
    }
    private static func holdsFirstResponder(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains { holdsFirstResponder($0) }
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let x = pan.location(in: view).x
        let sign: CGFloat = heading ? 1 : -1
        switch pan.state {
        case .began:
            startX = x
            onDragStart()
            let animator = begin(to: !open)
            animator.startAnimation(); animator.pauseAnimation()
        case .changed:
            animator?.fractionComplete = min(max((x - startX) * sign / max(view.bounds.width, 1), 0), 0.999)
        case .ended:
            let travel = (x - startX) * sign, speed = pan.velocity(in: view).x * sign
            finish(speed >= 0 && (travel >= 40 || speed >= 130))
        case .cancelled, .failed:
            finish(false)
        default: break
        }
    }
    private func finish(_ completes: Bool) {
        guard let animator else { return }
        requested = completes ? heading : !heading
        animator.isReversed = !completes
        animator.continueAnimation(withTimingParameters: nil, durationFactor: 0)
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard animator == nil, let pan = recognizer as? UIPanGestureRecognizer else { return false }
        let speed = pan.velocity(in: view)
        return abs(speed.x) > abs(speed.y) && (open ? speed.x < 0 : speed.x > 0)
    }
    /// Vertical scrolling waits only until this pan has seen that the drag is not sideways.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }
}
#endif
