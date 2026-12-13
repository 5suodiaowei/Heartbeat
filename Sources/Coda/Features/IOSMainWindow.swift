import SwiftUI

#if os(iOS)
enum IPadChrome {
    case native
    case legacy
}

private struct IPadChromeKey: EnvironmentKey {
    static let defaultValue: IPadChrome = .legacy
}

private struct LegacyIPadSystemInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

private struct LegacyIPadKeyboardOverlapKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct NowPlayingTransitionNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var legacyIPadKeyboardOverlap: CGFloat {
        get { self[LegacyIPadKeyboardOverlapKey.self] }
        set { self[LegacyIPadKeyboardOverlapKey.self] = newValue }
    }

    var legacyIPadSystemInsets: EdgeInsets {
        get { self[LegacyIPadSystemInsetsKey.self] }
        set { self[LegacyIPadSystemInsetsKey.self] = newValue }
    }

    var nowPlayingTransitionNamespace: Namespace.ID? {
        get { self[NowPlayingTransitionNamespaceKey.self] }
        set { self[NowPlayingTransitionNamespaceKey.self] = newValue }
    }

    var iPadChrome: IPadChrome {
        get { self[IPadChromeKey.self] }
        set { self[IPadChromeKey.self] = newValue }
    }
}

@available(iOS 26.0, *)
private struct NativeIPadRoot: View {
    @Binding var path: [Destination]

    var body: some View {
        MainWindow(path: $path)
            .environment(\.iPadChrome, .native)
    }
}

private struct LegacyIPadRoot: View {
    @Binding var path: [Destination]
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastActiveSystemInsets: EdgeInsets?
    @State private var keyboardOcclusion: CGFloat = 0

    var body: some View {
        // Keep one full-window canvas. Keyboard avoidance is applied once,
        // explicitly, to destinations and chrome rather than to this root.
        GeometryReader { viewport in
            let isCompact = viewport.size.width < WindowLayout.compactWidth
            let insets = scenePhase == .active ? viewport.safeAreaInsets
                : (lastActiveSystemInsets ?? viewport.safeAreaInsets)
            MainWindow(path: $path)
                .environment(\.iPadChrome, .legacy)
                .environment(\.legacyIPadSystemInsets, insets)
                .environment(\.legacyIPadKeyboardOverlap,
                             max(0, keyboardOcclusion - insets.bottom))
                .ignoresSafeArea(.container, edges: isCompact ? [] : .vertical)
                .onAppear {
                    if scenePhase == .active { lastActiveSystemInsets = viewport.safeAreaInsets }
                }
                .onChange(of: viewport.safeAreaInsets) { next in
                    if scenePhase == .active { lastActiveSystemInsets = next }
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { lastActiveSystemInsets = viewport.safeAreaInsets }
                }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .background(LegacyIPadKeyboardObserver(occlusion: $keyboardOcclusion))
    }
}

@MainActor
private protocol LegacyKeyboardSafeAreaHosting {
    func configureLegacySafeArea(ownsContainerInsets: Bool, preservesContainerInsets: Bool)
}

extension UIHostingController: LegacyKeyboardSafeAreaHosting {
    fileprivate func configureLegacySafeArea(ownsContainerInsets: Bool, preservesContainerInsets: Bool) {
        if #available(iOS 16.4, *) {
            let excluded: SafeAreaRegions = ownsContainerInsets ? .all : .keyboard
            // The wide canvas owns its insets. Compact navigation restores
            // container regions so UIKit can reserve the real bar and indicators.
            let next = preservesContainerInsets
                ? safeAreaRegions.union(.container).subtracting(.keyboard)
                : safeAreaRegions.subtracting(excluded)
            if safeAreaRegions != next { safeAreaRegions = next }
        }
    }
}

@MainActor
private func configureLegacyHostingSafeAreas(_ controller: UIViewController,
                                            insideNavigation: Bool = false,
                                            preservesContainerInsets: Bool? = nil) {
    let preservesContainerInsets = preservesContainerInsets
        ?? ((controller.viewIfLoaded?.window?.bounds.width ?? .infinity) < WindowLayout.compactWidth)
    let ownsContainerInsets = insideNavigation || controller is UINavigationController
    (controller as? LegacyKeyboardSafeAreaHosting)?
        .configureLegacySafeArea(ownsContainerInsets: ownsContainerInsets,
                                  preservesContainerInsets: preservesContainerInsets)
    for child in controller.children {
        configureLegacyHostingSafeAreas(child, insideNavigation: ownsContainerInsets,
                                        preservesContainerInsets: preservesContainerInsets)
    }
}

/// A pushed destination can get a new hosting controller without resizing the
/// window. Configure that controller before it accepts text input as well.
struct LegacyIPadHostingSafeAreaProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.scheduleConfiguration() }

    final class Probe: UIView {
        private var pending = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleConfiguration()
        }
        func scheduleConfiguration() {
            guard window != nil, !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                if let root = self.window?.rootViewController { configureLegacyHostingSafeAreas(root) }
            }
        }
    }
}

/// Observe the keyboard in this window's coordinates, independently of
/// SwiftUI's keyboard-safe-area propagation through NavigationStack on iOS 16.
private struct LegacyIPadKeyboardObserver: UIViewRepresentable {
    @Binding var occlusion: CGFloat

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.onChange = { height, duration in
            guard occlusion != height else { return }
            withAnimation(.easeOut(duration: duration)) { occlusion = height }
        }
    }

    static func dismantleUIView(_ view: Probe, coordinator: Void) {
        view.onChange = nil
    }

    final class Probe: UIView {
        var onChange: ((CGFloat, TimeInterval) -> Void)?
        private var keyboardFrame: CGRect?
        private var updatePending = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            for name in [UIResponder.keyboardWillChangeFrameNotification,
                         UIResponder.keyboardWillHideNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                                       name: name, object: nil)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        deinit { NotificationCenter.default.removeObserver(self) }

        @objc private func keyboardChanged(_ notification: Notification) {
            if let root = window?.rootViewController { configureLegacyHostingSafeAreas(root) }
            if notification.name == UIResponder.keyboardWillHideNotification {
                keyboardFrame = nil
            } else {
                keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            }
            publish(duration: notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey]
                    as? TimeInterval ?? 0.25)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !updatePending else { return }
            updatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updatePending = false
                if let root = self.window?.rootViewController {
                    configureLegacyHostingSafeAreas(root)
                }
                self.publish(duration: 0)
            }
        }

        private func publish(duration: TimeInterval) {
            guard let window else { return }
            guard let keyboardFrame else { onChange?(0, duration); return }
            let frame = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
            let covered = window.bounds.intersection(frame)
            // Floating/split keyboards must not collapse the whole page.
            let docked = !covered.isNull && covered.width >= window.bounds.width * 0.95
                && covered.maxY >= window.bounds.maxY - 1
            onChange?(docked ? covered.height : 0, duration)
        }
    }
}

struct IPadSplitStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationSplitViewStyle(.balanced)
    }
}

/// Before iOS 18 the player is presented by UIKit rather than `fullScreenCover`.
/// A full-screen cover takes the page underneath out of the window once it is
/// up, so dragging the player down showed a black window, and the page was put
/// back with a flash on dismissal. An over-full-screen presentation keeps the
/// page in place underneath for the whole time the player is shown.
///
/// UIKit only mounts the player here (no system animation). Opening, closing
/// and the handle drag all run through `CoverZoomMotion`, which grows the
/// player out of the mini player and shrinks it back, like the iOS 18 zoom.
private struct OverFullScreenCover<CoverContent: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onDismiss: () -> Void
    @ViewBuilder var content: () -> CoverContent

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        anchor.view.isAccessibilityElement = false
        return anchor
    }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.anchor = anchor
        coordinator.onDismiss = onDismiss
        coordinator.wantsPresented = { isPresented }
        let binding = $isPresented
        coordinator.requestDismiss = { binding.wrappedValue = false }
        coordinator.makeContent = { AnyView(content()) }
        if let hosting = coordinator.hosting { hosting.rootView = AnyView(content()) }
        coordinator.sync()
    }

    static func dismantleUIViewController(_ anchor: UIViewController, coordinator: Coordinator) {
        coordinator.wantsPresented = { false }
        coordinator.sync()
    }

    @MainActor
    final class Coordinator {
        weak var anchor: UIViewController?
        var hosting: UIHostingController<AnyView>?
        var onDismiss: () -> Void = {}
        var wantsPresented: () -> Bool = { false }
        var requestDismiss: () -> Void = {}
        var makeContent: () -> AnyView = { AnyView(EmptyView()) }
        private var motion: CoverZoomMotion?
        private var isTransitioning = false
        private var syncScheduled = false

        /// Brings UIKit in line with the binding. Runs after the current
        /// SwiftUI update and never starts a transition while one is running.
        func sync() {
            guard !syncScheduled else { return }
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncScheduled = false
                guard !self.isTransitioning else { return }
                if self.wantsPresented() { self.present() } else { self.dismiss() }
            }
        }

        private func present() {
            guard hosting == nil, let anchor, let window = anchor.view.window,
                  var top = window.rootViewController else { return }
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            let hosting = UIHostingController(rootView: makeContent())
            hosting.modalPresentationStyle = .overFullScreen
            hosting.modalPresentationCapturesStatusBarAppearance = true
            hosting.view.backgroundColor = .clear
            // Hidden until the motion takes over, so the first mounted frame
            // never shows the player at full size.
            hosting.view.alpha = 0
            self.hosting = hosting
            let motion = CoverZoomMotion(surface: hosting.view) { [weak self] in
                self?.requestDismiss()
            }
            self.motion = motion
            isTransitioning = true
            top.present(hosting, animated: false) { [weak self] in
                motion.open { [weak self] in
                    self?.isTransitioning = false
                    self?.sync()
                }
            }
        }

        private func dismiss() {
            guard let hosting else { return }
            guard let presenter = hosting.presentingViewController else {
                finishDismissal()
                return
            }
            isTransitioning = true
            let unmount = { [weak self] in
                presenter.dismiss(animated: false) { [weak self] in
                    self?.finishDismissal()
                }
            }
            if let motion { motion.close(completion: unmount) } else { unmount() }
        }

        private func finishDismissal() {
            motion?.invalidate()
            motion = nil
            hosting = nil
            isTransitioning = false
            onDismiss()
            sync()
        }
    }
}

/// Drives the pre-iOS 18 player surface: grows it out of the mini player,
/// follows a downward drag from the handle, and shrinks it back into the mini
/// player with the release velocity. The surface keeps its full-size layout
/// throughout; only its transform and a rounded mask change, so the lyrics
/// and the Metal background are never laid out at in-between sizes.
///
/// The drag is a UIKit recognizer measured in window coordinates: the surface
/// itself moves under the finger, so its own coordinates cannot be used.
@MainActor
private final class CoverZoomMotion: NSObject, UIGestureRecognizerDelegate {
    private weak var surface: UIView?
    private let requestDismiss: () -> Void
    private let mask = UIView()
    private var animator: UIViewPropertyAnimator?
    private var fadeAnimator: UIViewPropertyAnimator?
    private var pan: UIPanGestureRecognizer?
    /// Normalized release velocity for the next close, set by a dismissing drag.
    private var pendingCloseVelocity: CGFloat = 0
    private var dragStart: CGFloat = 0

    private static let dragCornerRadius: CGFloat = 36
    private static let dragMinimumScale: CGFloat = 0.86

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    init(surface: UIView, requestDismiss: @escaping () -> Void) {
        self.surface = surface
        self.requestDismiss = requestDismiss
        super.init()
        mask.backgroundColor = .black
        mask.layer.cornerCurve = .continuous
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        surface.addGestureRecognizer(pan)
        self.pan = pan
    }

    func invalidate() {
        animator?.stopAnimation(true)
        animator = nil
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        if let pan { pan.view?.removeGestureRecognizer(pan) }
        pan = nil
    }

    // MARK: Open / close

    func open(completion: @escaping () -> Void) {
        guard let surface else { completion(); return }
        surface.layoutIfNeeded()
        // The player takes the handle drag and the close from its first frame:
        // both interrupt the open, so the transition ends for the presenter now
        // rather than when the spring finally settles.
        defer {
            pan?.isEnabled = true
            completion()
        }
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 1 }) { position in
                if position == .end { self.settleOpen() }
            }
            return
        }
        apply(collapsedGeometry(of: surface), to: surface)
        surface.alpha = 0
        // The player covers the mini player within the first few frames, so
        // the grow reads as one surface rather than a fade over a scale.
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            surface.alpha = 1
        }
        // Response-based like the iOS 18 zoom: a soft start, no hard stop.
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(response: 0.5, dampingFraction: 0.94)
        )
        animator.addAnimations { self.apply(.expanded(surface.bounds), to: surface) }
        run(animator) { position in
            if position == .end { self.settleOpen() }
        }
    }

    func close(completion: @escaping () -> Void) {
        guard let surface else { completion(); return }
        pan?.isEnabled = false
        let velocity = pendingCloseVelocity
        pendingCloseVelocity = 0
        animator?.stopAnimation(true)
        animator = nil
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 0 }) { _ in
                completion()
            }
            return
        }
        if surface.mask == nil { installMask(on: surface, geometry: .expanded(surface.bounds)) }
        let target = collapsedGeometry(of: surface)
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(response: 0.42, dampingFraction: 1, velocity: velocity)
        )
        animator.addAnimations { self.apply(target, to: surface) }
        guard target.fades else {
            run(animator) { _ in completion() }
            return
        }
        // Cross-fade into the mini player as the shrink lands. The fade, not
        // the spring's long settling tail, ends the transition.
        var finished = false
        let finish = { [weak self] in
            guard !finished else { return }
            finished = true
            self?.animator?.stopAnimation(true)
            self?.animator = nil
            self?.fadeAnimator = nil
            completion()
        }
        let fade = UIViewPropertyAnimator(duration: 0.2, controlPoint1: CGPoint(x: 0.42, y: 0),
                                          controlPoint2: CGPoint(x: 1, y: 1)) { surface.alpha = 0 }
        fade.addCompletion { _ in finish() }
        fadeAnimator = fade
        run(animator) { _ in finish() }
        fade.startAnimation(afterDelay: velocity > 1 ? 0.1 : 0.16)
    }

    /// A spring described like SwiftUI's `.spring(response:dampingFraction:)`.
    /// UIKit derives the duration from it, so the motion never stops abruptly.
    private static func spring(response: CGFloat, dampingFraction: CGFloat,
                               velocity: CGFloat = 0) -> UISpringTimingParameters {
        let stiffness = pow(2 * .pi / response, 2)
        let damping = 4 * .pi * dampingFraction / response
        return UISpringTimingParameters(mass: 1, stiffness: stiffness, damping: damping,
                                        initialVelocity: CGVector(dx: velocity, dy: velocity))
    }

    private func settleOpen() {
        guard let surface else { return }
        surface.transform = .identity
        surface.alpha = 1
        surface.mask = nil
        pan?.isEnabled = true
    }

    private func run(_ animator: UIViewPropertyAnimator,
                     completion: @escaping (UIViewAnimatingPosition) -> Void) {
        self.animator = animator
        animator.addCompletion { [weak self] position in
            if self?.animator === animator { self?.animator = nil }
            completion(position)
        }
        animator.startAnimation()
    }

    // MARK: Geometry

    private struct Geometry {
        var transform: CGAffineTransform
        /// Visible part of the surface, in its own (untransformed) bounds.
        var maskFrame: CGRect
        var cornerRadius: CGFloat
        var fades = false

        static func expanded(_ bounds: CGRect) -> Geometry {
            Geometry(transform: .identity, maskFrame: bounds, cornerRadius: 0)
        }
    }

    /// The surface scaled to the mini player's width, centered on it, and
    /// masked to a strip of the mini player's height. Without a visible mini
    /// player it slides off the bottom edge instead.
    private func collapsedGeometry(of surface: UIView) -> Geometry {
        let bounds = surface.bounds
        guard let window = surface.window,
              let zoomSource = NowPlayingZoomSource.source(within: window.bounds),
              bounds.width > 0 else {
            return Geometry(
                transform: CGAffineTransform(translationX: 0, y: bounds.height),
                maskFrame: bounds,
                cornerRadius: 0
            )
        }
        // The surface fills the window, so window and surface centers agree.
        let source = zoomSource.frame
        let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let scale = max(0.05, source.width / bounds.width)
        let height = min(bounds.height, source.height / scale)
        let radius = zoomSource.cornerRadius / scale
        return Geometry(
            transform: CGAffineTransform(translationX: source.midX - center.x, y: source.midY - center.y)
                .scaledBy(x: scale, y: scale),
            maskFrame: CGRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height),
            cornerRadius: radius,
            fades: true
        )
    }

    private func dragGeometry(of surface: UIView, translation: CGFloat) -> Geometry {
        let bounds = surface.bounds
        let progress = min(1, max(0, translation) / max(1, bounds.height))
        let scale = 1 - (1 - Self.dragMinimumScale) * progress
        let radius = Self.dragCornerRadius * min(1, translation / 40)
        return Geometry(
            transform: CGAffineTransform(translationX: 0, y: max(0, translation))
                .scaledBy(x: scale, y: scale),
            maskFrame: bounds,
            cornerRadius: max(0, radius) / scale
        )
    }

    private func installMask(on surface: UIView, geometry: Geometry) {
        mask.frame = geometry.maskFrame
        mask.layer.cornerRadius = geometry.cornerRadius
        surface.mask = mask
    }

    private func apply(_ geometry: Geometry, to surface: UIView) {
        if surface.mask == nil { surface.mask = mask }
        surface.transform = geometry.transform
        mask.frame = geometry.maskFrame
        mask.layer.cornerRadius = geometry.cornerRadius
    }

    // MARK: Drag

    /// Only drags that start on the handle row and head downward close the
    /// player; elsewhere drags stay with lyrics and controls.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer, let surface else { return false }
        let velocity = pan.velocity(in: surface.window)
        guard velocity.y > abs(velocity.x) else { return false }
        let inset = surface.safeAreaInsets
        let height = surface.bounds.height - inset.top - inset.bottom
        let handleInset = UIDevice.current.userInterfaceIdiom == .pad
            ? NowPlayingSplitGeometry.verticalInset(height: height)
            : NowPlayingPresentationMetrics.indicatorTopSpacing
        return pan.location(in: surface).y <= inset.top + handleInset + 44
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let surface else { return }
        // Window coordinates do not move with the surface under the finger.
        let translation = pan.translation(in: surface.window).y
        switch pan.state {
        case .began:
            // May interrupt the open; the drag continues from full size.
            animator?.stopAnimation(true)
            animator = nil
            surface.alpha = 1
            dragStart = translation
            if !reduceMotion { installMask(on: surface, geometry: .expanded(surface.bounds)) }
        case .changed:
            let distance = max(0, translation - dragStart)
            if reduceMotion {
                surface.alpha = 1 - min(1, distance / max(1, surface.bounds.height))
            } else {
                apply(dragGeometry(of: surface, translation: distance), to: surface)
            }
        case .ended, .cancelled, .failed:
            let distance = max(0, translation - dragStart)
            let velocity = pan.state == .ended ? pan.velocity(in: surface.window).y : 0
            if pan.state == .ended, NowPlayingPresentationMetrics.shouldDismiss(
                translation: distance,
                predictedTranslation: distance + velocity * 0.25
            ) {
                pendingCloseVelocity = closeVelocity(of: surface, velocity: velocity)
                requestDismiss()
            } else {
                springBack(surface, velocity: velocity)
            }
        default:
            break
        }
    }

    /// UIKit springs take velocity relative to the distance left to travel.
    private func closeVelocity(of surface: UIView, velocity: CGFloat) -> CGFloat {
        guard velocity > 0 else { return 0 }
        let current = surface.transform.ty
        let target = collapsedGeometry(of: surface).transform.ty
        let remaining = target - current
        guard abs(remaining) > 1 else { return 0 }
        return min(8, max(0, velocity / remaining))
    }

    private func springBack(_ surface: UIView, velocity: CGFloat) {
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeOut) { surface.alpha = 1 }) { _ in
                self.settleOpen()
            }
            return
        }
        let remaining = surface.transform.ty
        let relative = remaining > 1 ? min(8, max(0, -velocity / remaining)) : 0
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(response: 0.38, dampingFraction: 0.86, velocity: relative)
        )
        animator.addAnimations { self.apply(.expanded(surface.bounds), to: surface) }
        run(animator) { position in
            if position == .end { self.settleOpen() }
        }
    }
}

/// Before iOS 18 SwiftUI inherits UIKit's rotation animation and interpolates
/// the whole player's layout from the old size to the new one, so lyrics and
/// controls are drawn at in-between sizes and clipped while the screen turns.
/// While this flag is set the cover drops that inherited animation: the player
/// takes its final layout at once and turns with the window, like UIKit views.
@MainActor
enum CoverRotation {
    static let didEnd = Notification.Name("CoverRotationDidEnd")
    /// Counted, so a turn that starts before the previous one finishes keeps
    /// the flag set until both have ended.
    private static var active = 0
    static var isActive: Bool { active > 0 }

    static func begin() { active += 1 }

    static func end() {
        guard active > 0 else { return }
        active -= 1
        if active == 0 { NotificationCenter.default.post(name: didEnd, object: nil) }
    }
}

/// Before iOS 18 the cover's window bounds turn through in-between sizes while
/// its content already has the final layout, and the transparent cover would
/// show the page underneath at the corners. This embedded controller receives
/// the system's rotation callbacks and drops the frame animations UIKit gives
/// the cover's native views during the turn, so the content keeps its final
/// size and only the cover's center follows the turning window. (1.0.4: the
/// background snapshot behind the cover is gone with the old fluid background;
/// the new player background is SwiftUI-rendered and has no native view to snap.)
private struct CoverRotationBackdrop: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private var coverSurface: UIView? {
            var root: UIViewController = self
            while let parent = root.parent { root = parent }
            return root.view
        }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewWillTransition(to size: CGSize,
                                         with coordinator: UIViewControllerTransitionCoordinator) {
            // Set before super: UIKit resizes the cover right after this call.
            CoverRotation.begin()
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { [weak self] _ in
                // The cover already has its final layout, but UIKit also gives
                // the cover and the native views inside it (such as the Metal
                // background) frame animations from the old size. Drop them:
                // the content keeps its final size and only the cover's center
                // follows the turning window, so everything stays centered.
                guard let surface = self?.coverSurface else { return }
                Self.settle(surface)
                DispatchQueue.main.async { Self.settle(surface) }
            }) { _ in
                CoverRotation.end()
            }
        }

        private static func settle(_ surface: UIView) {
            surface.layer.removeAnimation(forKey: "bounds.size")
            surface.layer.removeAnimation(forKey: "bounds.origin")
            func settleDescendants(of layer: CALayer) {
                for child in layer.sublayers ?? [] {
                    for key in ["position", "bounds.size", "bounds.origin", "anchorPoint"] {
                        child.removeAnimation(forKey: key)
                    }
                    settleDescendants(of: child)
                }
            }
            settleDescendants(of: surface.layer)
        }
    }
}

public struct IOSMainWindow: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var player = PlayerService.shared
    @StateObject private var listenTogether = ListenTogetherStore(player: PlayerService.shared)
    @StateObject private var account = AccountStore.shared
    @StateObject private var settings = SettingsManager.shared
    @StateObject private var toasts = ToastCenter.shared
    @StateObject private var updater = IOSUpdater.shared
    @StateObject private var artworkStore = NowPlayingArtworkStore()
    /// Mini-player artwork anchor the player cover zooms from/to (iPhone).
    @StateObject private var nowPlayingSource = IMusicNowPlayingSource()
    @State private var pendingPlayerDestination: (() -> Void)?
    @Namespace private var nowPlayingTransition
    @Environment(\.colorScheme) private var systemColorScheme

    /// The app's intended scheme, read on this ancestor so the search-active
    /// tab environment can't invert it (#31).
    private var resolvedColorScheme: ColorScheme {
        settings.appearance.preferredColorScheme ?? systemColorScheme
    }

    @State private var selectedTab: IOSTab = .home
    /// The account avatar menu (separate glass circle beside the
    /// tab bar) is open; the shell hides the mini player while it
    /// is, the way the system menu takes over the bottom chrome.
    @State private var accountMenuOpen = false
    /// The system tab bar is minimized (scrolling down): reported
    /// by the mini-player accessory, whose placement turns
    /// `.inline` exactly then. Drives the avatar circle shrinking
    /// to the collapsed tab circle's diameter. Kept across the
    /// accessory hiding (menu open / landscape) — the last known
    /// placement is still the bar's state when it returns.
    @State private var tabBarMinimized = false
    /// Dummy query for the account placeholder tab's `.searchable`:
    /// iOS 27 only separates the search-role tab into its circle
    /// when the tab actually carries a search field (every working
    /// example pairs role + searchable + searchTabSelection; a bare
    /// Color.clear placeholder stayed in the bar as a fourth
    /// "Search" tab on device). Never typed into — selection of
    /// the tab is intercepted before its content can show.
    @State private var accountSearchText = ""

    /// Whether the iPhone is in landscape, read by THIS shell from the
    /// window's own size — never reported up by a page. The shell's
    /// mini-player (the TabView bottom accessory on iOS 26+, or the
    /// legacy bottom bar below it) is a pure function of this flag, so
    /// it cannot get stuck: rotating back to portrait restores it in
    /// the same layout pass, and no page can leave a hide behind. The
    /// gate matches the pages' own landscape gate
    /// (`phoneLayout.isEnabled && width >= 600 && height <= width`);
    /// this branch is already iPhone-only, so `phoneLayout` is implied.
    /// The tab bar itself is hidden per page by a stateless `.toolbar`
    /// modifier (that already worked); only the mini-player — the
    /// stateful part — moved to the shell. Pages do not hide the shell
    /// any more; they only draw their own landscape row (see
    /// `LandscapeCoverFlowHost.swift`).

    @State private var showLogin = false
    /// 冷启动开屏封面墙：每次冷启动显示，点「音乐」后淡出；
    /// @State 随进程存活，从后台切回不重播。
    @State private var splashDismissed = false
    @State private var homePath: [Destination] = []
    @State private var searchPath: [Destination] = []
    @State private var libraryPath: [Destination] = []
    /// Re-taps of the already-selected tab, per tab; each stack reads
    /// its own count through `\.tabReselectCount` and the tab root's
    /// scroll view scrolls to the top when it changes.
    @State private var tabReselectCounts: [IOSTab: Int] = [:]
    @State private var iPadPath: [Destination] = []
    /// Last seen depth of each path above, to tell a push (tap a card/row
    /// into a detail page) from a pop or a reset.
    @State private var pathDepths = [0, 0, 0, 0]

    public init() {}

    public var body: some View {
        presentationRoot
            .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
            .modifier(OfflinePlaybackAlert(player: player, onDownloads: { openDestination(.downloaded) }, enabled: !player.showNowPlaying))
            .modifier(MeteredDownloadAlert(enabled: !player.showNowPlaying))
            // 注意顺序：这两个一起听 modifier 自己读 @EnvironmentObject，
            // 必须放在 .environmentObject(...) 里面（即写在它们前面），
            // 否则启动时找不到 AccountStore/ListenTogetherStore 直接闪退。
            .coordinateListenTogether()
            .recognizesListenTogetherClipboardInvitation()
            .environmentObject(player)
            .environmentObject(listenTogether)
            .environmentObject(account)
        .onChange(of: account.sessionRevision) { _ in
            // Zero the depths first so the reset itself doesn't tick
            // like a back-button pop in notePathDepth.
            pathDepths = [0, 0, 0, 0]
            homePath = []; searchPath = []; libraryPath = []; iPadPath = []
        }
        // Tapping a playlist / album / artist / chart card or row into its
        // detail page buzzes at the chosen 触感反馈 strength, wherever the
        // tap lives: every NavigationLink and openDestination push lands
        // on one of these paths. Pops (the system back button, swipe-back)
        // shrink a path and tick the same way; coalescing in
        // IMusicHaptics keeps a tap that both ticks itself and moves a
        // path (card tap, tab re-select pop-to-root) to a single tick.
        // Tab switches tick here too, covering the iOS 26 system TabView
        // whose items are not Buttons (the GlassTabBar buttons tick
        // themselves and coalesce with this).
        .onChange(of: selectedTab) { _ in IMusicHaptics.lightImpact() }
        .onChange(of: homePath) { notePathDepth($0, slot: 0) }
        .onChange(of: searchPath) { notePathDepth($0, slot: 1) }
        .onChange(of: libraryPath) { notePathDepth($0, slot: 2) }
        .onChange(of: iPadPath) { notePathDepth($0, slot: 3) }
            .environmentObject(settings)
            .environmentObject(toasts)
            .environmentObject(artworkStore)
            .tint(Theme.accent)
            .preferredColorScheme(settings.appearance.preferredColorScheme)
            .environment(\.openLogin, { showLogin = true })
            .environment(\.openDestination, openDestination)
            .environment(\.switchTab, switchTab)
            .modifier(PlaybackLifecycle())
            .task(priority: .utility) {
                // 开屏头一秒不抢主线程：下载恢复/账号 bootstrap
                // 都是后台活，晚 0.9 秒不影响进主页（主页数据
                // 本来就异步加载，登录态判断走同步 cookie）。
                try? await Task.sleep(nanoseconds: 900_000_000)
                await DownloadManager.shared.start()
                await account.bootstrap()
                if settings.autoCheckUpdates {
                    IOSUpdater.shared.check(interactive: false)
                }
            }
            .task(id: needsSharedArtwork) {
                artworkStore.setArtworkNeeded(needsSharedArtwork)
            }
            .sheet(isPresented: $updater.showSheet) {
                IOSUpdaterSheet()
            }
            .sheet(isPresented: $showLogin) {
                LoginSheet()
                    .environmentObject(account)
                    .environmentObject(toasts)
            }
            .modifier(FirstLaunchOnboarding())
            .overlay {
                if !splashDismissed {
                    SplashCoverWallView {
                        withAnimation(.easeOut(duration: 0.35)) { splashDismissed = true }
                    }
                    .environmentObject(account)
                    // 开屏深浅跟设置里的主题模式走（默认深色），不看系统外观。
                    // overlay 挂在根视图 .preferredColorScheme 外面，不单独加
                    // 这一行，开屏读到的就是系统深浅。
                    .preferredColorScheme(settings.appearance.preferredColorScheme)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if !player.showNowPlaying, let toast = toasts.current {
                        ToastView(toast: toast)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if !player.hasCurrentTrack {
                        PlaybackHandoffBanner()
                    }
                }
                .padding(.top, 8)
            }
            .animation(.spring(duration: 0.3), value: toasts.current)
            .animation(.spring(duration: 0.35), value: player.hasCurrentTrack)
    }

    /// The player loads its own artwork; the shared copy serves the ambient background.
    private var needsSharedArtwork: Bool {
        settings.showMainWindowAmbientBackground
    }

    @ViewBuilder
    private var presentationRoot: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            imusicNowPlayingRoot
        } else if #available(iOS 18.0, *) {
            zoomNowPlayingRoot
        } else {
            coverNowPlayingRoot
        }
    }

    /// iPhone uses the custom cover: the player springs out of the
    /// mini-player artwork (0.56s) and collapses back into it (0.46s), with
    /// the artwork flying between the two surfaces and a drag-to-close.
    /// iPad keeps Coda's own full-screen cover / zoom presentation.
    private var imusicNowPlayingRoot: some View {
        appContent
            .environment(\.imusicNowPlayingSource, nowPlayingSource)
            .background(
                IMusicNowPlayingCover(isPresented: $player.showNowPlaying, source: nowPlayingSource) {
                    IMusicNowPlayingPresentation(isPresented: $player.showNowPlaying) {
                        NowPlayingView(onOpenDestination: openPlayerDestination, backgroundColorScheme: resolvedColorScheme)
                            .environmentObject(player)
                            .environmentObject(account)
                            .environmentObject(settings)
                            // The cover is a UIKit presentation: it does not
                            // inherit this tree's environment, so every object
                            // the player reads must be listed here. Missing
                            // listenTogether crashed on rotate: portrait shows
                            // the portrait page (no badge), landscape mounts
                            // the badge, which reads this store.
                            .environmentObject(listenTogether)
                    }
                    .modifier(NowPlayingLoginPresenter())
                    .modifier(ToastOverlay())
                }
                .frame(width: 0, height: 0)
            )
            .onChange(of: player.showNowPlaying) { shown in
                if !shown { finishPlayerDismissal() }
            }
    }

    @available(iOS 18.0, *)
    private var zoomNowPlayingRoot: some View {
        appContent
            .fullScreenCover(isPresented: $player.showNowPlaying, onDismiss: finishPlayerDismissal) {
                systemNowPlayingPresentation
                    .navigationTransition(
                        .zoom(
                            sourceID: NowPlayingTransitionID.surface,
                            in: nowPlayingTransition
                        )
                    )
            }
    }

    @ViewBuilder
    private var systemNowPlayingPresentation: some View {
        if #available(iOS 16.4, *) {
            nowPlayingPresentation()
                .presentationBackground(.clear)
        } else {
            nowPlayingPresentation()
        }
    }

    /// iOS 16–17 present the player over the full screen through UIKit, so the
    /// system owns sizing, safe areas and rotation while the page stays in
    /// place underneath. The system zoom transition is iOS 18+, so the cover
    /// zooms out of the mini player and closes by handle drag on its own.
    private var coverNowPlayingRoot: some View {
        appContent
            .background(
                OverFullScreenCover(isPresented: $player.showNowPlaying, onDismiss: finishPlayerDismissal) {
                    systemNowPlayingPresentation
                        .transaction { transaction in
                            guard CoverRotation.isActive else { return }
                            transaction.animation = nil
                            transaction.disablesAnimations = true
                        }
                        .background(CoverRotationBackdrop())
                        // A UIKit presentation does not inherit this tree's environment.
                        .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
                        .environmentObject(player)
                        .environmentObject(account)
                        .environmentObject(settings)
                        .environmentObject(toasts)
                        .environmentObject(artworkStore)
                        .tint(Theme.accent)
                        .preferredColorScheme(settings.appearance.preferredColorScheme)
                        .environment(\.openLogin, { showLogin = true })
                        .environment(\.openDestination, openDestination)
                        // iPadOS 16 does not keep scenePhase current inside a
                        // UIKit-presented host; pass the window's own phase.
                        .environment(\.scenePhase, scenePhase)
                }
            )
    }

    private func openPlayerDestination(_ destination: Destination) {
        guard player.showNowPlaying else {
            openDestination(destination)
            return
        }
        pendingPlayerDestination = { openDestination(destination) }
        player.showNowPlaying = false
    }

    private func finishPlayerDismissal() {
        let destination = pendingPlayerDestination
        pendingPlayerDestination = nil
        destination?()
    }

    @ViewBuilder
    private var appContent: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            if #available(iOS 26.0, *) {
                NativeIPadRoot(path: $iPadPath)
            } else {
                LegacyIPadRoot(path: $iPadPath)
            }
        } else {
            GeometryReader { proxy in
                tabInterface(
                    isLandscapePhone: proxy.size.width >= 600 && proxy.size.height <= proxy.size.width
                )
                .overlay {
                    if settings.showMainWindowAmbientBackground {
                        MainWindowAmbientBackground(
                            colors: artworkStore.colors,
                            intensity: settings.mainWindowAmbientBackgroundIntensity
                        )
                        .ignoresSafeArea()
                    }
                }
            }
        }
    }

    private func nowPlayingPresentation(
        showsDismissIndicator: Bool = true
    ) -> some View {
        IOSNowPlayingPresentation(
            isPresented: $player.showNowPlaying,
            showsDismissIndicator: showsDismissIndicator,
            deferDismissCompletion: { pendingPlayerDestination = $0 }
        ) {
            NowPlayingView(onOpenDestination: openPlayerDestination, backgroundColorScheme: resolvedColorScheme)
                .environmentObject(player)
                .environmentObject(account)
                .environmentObject(settings)
                // Same UIKit-presentation gap as the iPhone cover above:
                // the badge in the landscape layout reads this store.
                .environmentObject(listenTogether)
        }
        .modifier(NowPlayingLoginPresenter())
        // The cover sits above the root overlay, so it shows toasts itself.
        .modifier(ToastOverlay())
    }

    /// Portrait iPhone uses the system TabView again on iOS 26
    /// (native capsule drag / refraction / minimize / bottom
    /// accessory), with the account avatar as a separate glass
    /// circle beside the bar — the way the system separates the
    /// search circle. Below iOS 26 the legacy GlassTabBar carries
    /// the tabs and the same avatar circle sits beside it.
    @ViewBuilder
    private func tabInterface(isLandscapePhone: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            iOS26TabInterface(isLandscapePhone: isLandscapePhone)
        } else {
            customTabInterface(isLandscapePhone: isLandscapePhone)
        }
        #else
        customTabInterface(isLandscapePhone: isLandscapePhone)
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private func iOS26TabInterface(isLandscapePhone: Bool) -> some View {
        ZStack {
            iOS26TabView
                // The tab bar shrinks away while scrolling down a
                // list and comes back on scroll up.
                .tabBarMinimizeBehavior(.onScrollDown)
                // Landscape owns the bottom of the screen: the
                // accessory mini-player goes, from the shell's own
                // orientation reading. The landscape row (drawn by
                // the page) is the only bottom chrome. Rotating
                // back to portrait restores it at once. The account
                // menu hides it too, while it is open. (The tab bar
                // itself is hidden per page by a stateless
                // `.toolbar` modifier — that already worked and
                // stays where it was; only the accessory, the
                // stateful part, moved to the shell.)
                .modifier(MiniPlayerAccessoryModifier(
                    transitionNamespace: nowPlayingTransition,
                    colorScheme: resolvedColorScheme,
                    isHidden: isLandscapePhone || accountMenuOpen,
                    isMinimized: $tabBarMinimized
                ))
            // The avatar circle floats level with the system tab
            // bar, separated from it like the search circle. The
            // chrome frame ignores the safe area so its bottom
            // inset is measured from the screen edge, where the
            // system bar's own geometry lives. Landscape hides it
            // with the rest of the shell chrome.
            // Measured from the device screenshot: the system bar
            // (and the accessory above it) spans 21pt margins, the
            // bar is 62 tall with its bottom 21 above the screen
            // edge, so a 62 circle at trailing/bottom 21 sits
            // exactly over the separated search-role circle, and
            // capsule + gap + circle spans the accessory's width.
            AccountAvatarChrome(isMenuOpen: $accountMenuOpen,
                                trailingInset: 21, bottomInset: 21,
                                buttonSize: 62,
                                isMinimized: tabBarMinimized,
                                minimizedButtonSize: IOSMiniPlayerBar.minimizedChromeHeight)
                .ignoresSafeArea(.container, edges: .bottom)
                .opacity(isLandscapePhone ? 0 : 1)
                .allowsHitTesting(!isLandscapePhone)
        }
        .onChange(of: isLandscapePhone) { landscape in
            if landscape { accountMenuOpen = false }
        }
    }

    /// Selection for the system TabView. The account circle is a
    /// search-role tab (below) only so the system shrinks the main
    /// capsule and separates a circle at the trailing end, making
    /// capsule + circle span the same width as the mini-player
    /// accessory. Tapping it must not switch pages: the setter
    /// swallows `.account` and opens the account split menu over
    /// the current page instead. (The avatar cluster floats over
    /// the circle and normally takes the tap itself; this is the
    /// backstop for taps that land on the circle's edge.)
    private var tabSelection: Binding<IOSTab> {
        Binding(get: { selectedTab }, set: { tab in
            if tab == .account {
                IMusicHaptics.lightImpact()
                accountMenuOpen = true
            } else {
                selectedTab = tab
            }
        })
    }

    @available(iOS 26.0, *)
    private func tabLabel(_ title: String, systemImage: String,
                          tab: IOSTab) -> some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(selectedTab == tab ? Theme.accent : .primary)
    }

    @available(iOS 26.0, *)
    private var iOS26TabView: some View {
        TabView(selection: tabSelection) {
            // Custom labels with the selected colour baked in:
            // the TabView .tint alone left 资料库 selected white
            // on device (iOS 27.2) while 推荐 went red, and the
            // UITabBarAppearance proxy is ignored by the Liquid
            // Glass bar, so the label itself carries the red.
            Tab(value: .home) {
                tabStack(.home) { HomeView() }
            } label: {
                tabLabel("推荐", systemImage: "house", tab: .home)
            }
            // A regular tab: the search field lives in the page, not the bar,
            // and the 精选 playlist shelves sit under it.
            Tab(value: .search) {
                tabStack(.search) { SearchView(query: "").id(account.sessionRevision) }
            } label: {
                tabLabel("搜索", systemImage: "magnifyingglass", tab: .search)
            }
            Tab(value: .library) {
                tabStack(.library) { LibraryView(showLogin: $showLogin) }
            } label: {
                tabLabel("资料库", systemImage: "square.stack", tab: .library)
            }
            // The avatar's spot: a search-role tab is the one tab
            // iOS 26 separates into its own circle at the trailing
            // end, shrinking the main capsule so the two together
            // span the accessory's width. Its system label (the
            // magnifier) sits under the avatar cluster floating
            // exactly over the circle, and selection is intercepted
            // in `tabSelection`, so this content never shows.
            Tab(value: .account, role: .search) {
                NavigationStack {
                    Color.clear
                        .searchable(text: $accountSearchText)
                }
            }
        }
        // Selected tab icon/label in the accent red. The root
        // tint alone doesn't reach the system tab bar items
        // (资料库 selected rendered white), so set it on the
        // TabView itself; unselected items keep the system
        // colour, and the pages already run on this tint.
        .tint(Theme.accent)
        // iOS 27 keeps a search-role tab inside the bar by
        // default; this opt-in restores the iOS 26 behaviour —
        // the search tab separated into its own trailing circle,
        // main capsule shrunk — which is the spot the avatar
        // cluster covers. Without it the placeholder shows as a
        // fourth "Search" tab in the capsule (device, iOS 27.2).
        .tabViewSearchActivation(.searchTabSelection)
    }
    #endif

    private func customTabInterface(isLandscapePhone: Bool) -> some View {
        ZStack(alignment: .bottom) {
            ZStack {
                page(.home) { tabStack(.home) { HomeView() } }
                page(.search) { tabStack(.search) { SearchView(query: "").id(account.sessionRevision) } }
                page(.library) { tabStack(.library) { LibraryView(showLogin: $showLogin) } }
            }
            // No bottom safeAreaInset here: it never reaches the scroll
            // views inside the NavigationStacks. The pages carry the
            // chrome clearance in their content instead
            // (PlayerClearanceSpacer).

            legacyBottomBar
                .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
                // Landscape owns the bottom of the screen: hide the
                // shell's mini-player + tab bar with it (the landscape
                // page's own bottom row is the only mini-player).
                // An overlay, so hiding it takes no layout from the page.
                // Driven by the shell's own orientation reading, so
                // rotating back to portrait restores it at once.
                .opacity(isLandscapePhone ? 0 : 1)
                .allowsHitTesting(!isLandscapePhone)

            // The avatar circle beside the legacy bar, level with
            // its row (bottom margin + half the height difference).
            // The chrome frame is the safe area here, unlike the
            // iOS 26 overlay above.
            AccountAvatarChrome(
                isMenuOpen: $accountMenuOpen,
                trailingInset: Theme.Layout.FloatingChrome.horizontalMargin,
                bottomInset: Theme.Layout.FloatingChrome.bottomMargin
                    + (Theme.Layout.FloatingChrome.tabBarHeight - 56) / 2)
                .opacity(isLandscapePhone ? 0 : 1)
                .allowsHitTesting(!isLandscapePhone)
        }
        .onChange(of: isLandscapePhone) { landscape in
            if landscape { accountMenuOpen = false }
        }
    }

    /// The mini player sits above a tab bar that always stays
    /// expanded. The tab bar leaves room on its right for the
    /// separate avatar circle; the mini player hides while the
    /// account menu is open.
    private var legacyBottomBar: some View {
        VStack(spacing: Theme.Layout.FloatingChrome.barSpacing) {
            IOSMiniPlayerBar(presentation: .legacyOverlay)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                .nowPlayingTransitionSource(in: nowPlayingTransition)
                .opacity(accountMenuOpen ? 0 : 1)
                .allowsHitTesting(!accountMenuOpen)
                .animation(.easeOut(duration: 0.18), value: accountMenuOpen)

            GlassTabBar(items: IOSTab.barItems, selection: $selectedTab, onReselect: reselectTab)
                .frame(height: Theme.Layout.FloatingChrome.tabBarHeight)
                // Avatar circle (56) + gap (10) beside the bar.
                .padding(.trailing, 66)
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
    }

    private func popToRoot(_ tab: IOSTab) {
        switch tab {
        case .home: homePath = []
        case .search: searchPath = []
        case .library: libraryPath = []
        case .account: break
        }
    }

    /// Re-tapping the selected tab, the system TabView behaviour: on
    /// the root it scrolls the page back to the top; from a pushed
    /// page it pops to the root first and scrolls to the top once the
    /// pop has landed. The count bump is what the root's scroll view
    /// observes (`\.tabReselectCount`).
    private func reselectTab(_ tab: IOSTab) {
        let bump = { tabReselectCounts[tab, default: 0] += 1 }
        guard !binding(for: tab).wrappedValue.isEmpty else {
            bump()
            return
        }
        popToRoot(tab)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            // Still on the root: if the user already pushed somewhere
            // new, leave that page (and the root under it) alone.
            if binding(for: tab).wrappedValue.isEmpty { bump() }
        }
    }

    /// Tab switch for the landscape 3D bottom row: tapping a tab
    /// REPLACES the page with that tab's root (Coda), instead of pushing
    /// onto the current tab's path like `openDestination` does. The
    /// target tab's path is cleared first, so the switch lands on its
    /// root, never on a page pushed there earlier. Re-tapping the
    /// current tab pops that tab to its root — the GlassTabBar's
    /// `onReselect` behaviour (the iOS 26 TabView has no re-select
    /// handler of its own, so the row follows the app's own tab bar).
    private func switchTab(_ tab: IOSTab) {
        popToRoot(tab)
        if tab != selectedTab { selectedTab = tab }
    }

    private func notePathDepth(_ path: [Destination], slot: Int) {
        if path.count != pathDepths[slot] { IMusicHaptics.lightImpact() }
        pathDepths[slot] = path.count
    }

    private func openDestination(_ destination: Destination) {
        player.showNowPlaying = false
        if UIDevice.current.userInterfaceIdiom == .pad {
            iPadPath.appendIfNotCurrent(destination)
            return
        }

        let path = binding(for: selectedTab)
        var destinations = path.wrappedValue
        destinations.appendIfNotCurrent(destination)
        path.wrappedValue = destinations
    }

    @ViewBuilder
    private func tabStack<Content: View>(
        _ tab: IOSTab,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        NavigationStack(path: binding(for: tab)) {
            content().appDestinations()
                // Account menu open: the system tab bar hides, so
                // only the split cluster and menu sit at the
                // bottom (the mini player already hides). The tab
                // roots and pushed destinations apply the same
                // from the environment below; this covers the
                // stack root itself.
                .modifier(AccountMenuTabBarHidden(isOpen: accountMenuOpen))
        }
        .environment(\.accountMenuOpen, accountMenuOpen)
        .environment(\.currentTab, tab)
        .environment(\.tabReselectCount, tabReselectCounts[tab] ?? 0)
    }

    @ViewBuilder
    private func page<Content: View>(
        _ tab: IOSTab,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .opacity(selectedTab == tab ? 1 : 0)
            .allowsHitTesting(selectedTab == tab)
            .zIndex(selectedTab == tab ? 1 : 0)
    }

    private func binding(for tab: IOSTab) -> Binding<[Destination]> {
        switch tab {
        case .home: return $homePath
        case .search: return $searchPath
        case .library: return $libraryPath
        case .account: return $homePath
        }
    }
}

private enum NowPlayingTransitionID {
    static let surface = "now-playing-surface"
}

/// Login requested from the player must be presented by the player itself:
/// the main window is already presenting its full-screen cover on iOS 18+.
/// Keeping this state here also makes cancellation return to the same player.
private struct NowPlayingLoginPresenter: ViewModifier {
    @EnvironmentObject private var account: AccountStore
    @State private var showLogin = false

    func body(content: Content) -> some View {
        content
            .environment(\.openLogin, { showLogin = true })
            .sheet(isPresented: $showLogin) {
                LoginSheet()
                    .environmentObject(account)
            }
    }
}

// MARK: - Mini player bar for iOS

#if compiler(>=6.2)
@available(iOS 26.0, *)
private struct MiniPlayerAccessoryModifier: ViewModifier {
    let transitionNamespace: Namespace.ID
    let colorScheme: ColorScheme
    /// The phone is in landscape (the landscape page draws its own
    /// bottom row with its own mini-player) or the account menu is
    /// open: the accessory must go. Set by the shell from its own
    /// orientation reading — never by a page reporting back (see
    /// `IOSMainWindow`).
    var isHidden = false
    /// Written by the accessory content from its placement:
    /// `.inline` while the tab bar is minimized. The shell
    /// shrinks the avatar circle to match.
    @Binding var isMinimized: Bool

    /// Always attached so the TabView keeps its identity: adding the
    /// accessory later would rebuild every tab on first playback.
    /// Hiding is done with the iOS 26.2 `tabViewBottomAccessory(isEnabled:)`
    /// flag, not by emptying the content: since iOS 26.1 the system draws
    /// the accessory's glass pill even around an empty view, so the old
    /// `if !isHidden` form left an empty dark bar above the tab bar (and
    /// below the landscape bottom row) on every 3D page. `isEnabled`
    /// removes the pill itself, and flipping it keeps the selected tab.
    /// iOS 26.0–26.1 keep the old form: on 26.0 empty content still hides
    /// the pill; on 26.1 the empty pill can remain (the SDK that first
    /// ships the flag is Xcode 26.2's, so the gate is 26.2).
    func body(content: Content) -> some View {
        if #available(iOS 26.2, *) {
            content.tabViewBottomAccessory(isEnabled: !isHidden) {
                IOSMiniPlayerAccessory(transitionNamespace: transitionNamespace,
                                       isMinimized: $isMinimized)
                    .environment(\.colorScheme, colorScheme)
                    // Recreate the accessory when the flag flips, so a
                    // hide/show cycle cannot leave it laid out in the
                    // old geometry (on the way back to portrait it came
                    // back half-hidden behind the tab bar).
                    .id(isHidden)
            }
        } else {
            content.tabViewBottomAccessory {
                if !isHidden {
                    IOSMiniPlayerAccessory(transitionNamespace: transitionNamespace,
                                           isMinimized: $isMinimized)
                        .environment(\.colorScheme, colorScheme)
                }
            }
        }
    }
}

@available(iOS 26.0, *)
private struct IOSMiniPlayerAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let transitionNamespace: Namespace.ID
    /// The tab bar is minimized, for the shell's avatar circle.
    /// Placement is the one reliable signal: it flips to
    /// `.inline` as the bar collapses and back to `.expanded`
    /// as it returns, in step with the system animation.
    @Binding var isMinimized: Bool

    var body: some View {
        // Expanded, the player pill ends where the tab capsule
        // ends — it does not stretch over the avatar circle
        // beside the capsule. The system sizes the accessory
        // glass to its content, so the content is given the
        // capsule's width (full width minus the 62 avatar and
        // the 10 gap) and shifted left to keep the leading
        // edges aligned. Inline (minimized) the pill already
        // sits between the collapsed circle and the avatar, so
        // it keeps the system's width untouched.
        Group {
            if presentation == .bottomAccessory {
                GeometryReader { geometry in
                    IOSMiniPlayerBar(presentation: presentation)
                        .frame(width: geometry.size.width - 72)
                        .offset(x: -36)
                }
                .frame(height: 52)
            } else {
                IOSMiniPlayerBar(presentation: presentation)
            }
        }
        .nowPlayingTransitionSource(in: transitionNamespace)
        .onAppear { reportPlacement() }
        .onChange(of: placement) { _ in reportPlacement() }
    }

    private func reportPlacement() {
        guard let placement else { return }
        let minimized = placement == .inline
        guard minimized != isMinimized else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15)
                                   : .spring(response: 0.35,
                                             dampingFraction: 0.85)) {
            isMinimized = minimized
        }
    }

    private var presentation: IOSMiniPlayerBar.Presentation {
        let placementIsInline = placement.map { $0 == .inline }
        return NowPlayingPresentationMetrics.shouldUseInlineMiniPlayerLayout(
            placementIsInline: placementIsInline
        ) ? .inlineAccessory : .bottomAccessory
    }
}
#endif

extension View {
    @ViewBuilder
    func nowPlayingTransitionSource(in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            matchedTransitionSource(
                id: NowPlayingTransitionID.surface,
                in: namespace
            )
        } else {
            // Pre-18 the cover zooms out of the mini player by hand (see
            // CoverZoomMotion), so it needs the mini player's frame.
            modifier(NowPlayingZoomSourceReporter(cornerRadius: Theme.Layout.iPadChromeCornerRadius))
        }
    }
}

#endif
