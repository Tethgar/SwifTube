import AppKit
import SwiftUI

enum PlayerPortalRole {
    case stage
    case inline
    case shorts
}

/// Host view for the shared player surface. Hit testing is forwarded to the
/// SwiftUI chrome layered above it; the surface itself never needs mouse events.
final class PlayerPortalContainerView: NSView {
    let role: PlayerPortalRole
    weak var owner: PlayerSurfaceOwner?

    override var isFlipped: Bool { true }

    init(role: PlayerPortalRole, owner: PlayerSurfaceOwner) {
        self.role = role
        self.owner = owner
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        owner?.portalDidLayout(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        owner?.portalDidLayout(self)
    }
}

/// Owns the single `AVPlayerLayer`-backed surface for the window's lifetime.
/// It lives inline inside the watch page at rest and is moved into the stage
/// container for mini/fullscreen/transition presentation.
@MainActor
final class PlayerSurfaceOwner {
    let surface: PlayerSurfaceNSView
    private let player: PlayerController
    private(set) weak var stageContainer: PlayerPortalContainerView?
    private(set) weak var inlineContainer: PlayerPortalContainerView?
    private(set) weak var shortsContainer: PlayerPortalContainerView?
    private var inlineCorners: PlayerCornerRadii = .uniform(PlayerStageGeometry.inlineCornerRadius)
    private var watchSurfaceEnabled = false

    private enum DesiredHost {
        case hidden
        case inline
        case stage
        case shorts
    }
    private var desiredHost: DesiredHost = .hidden

    var onStageBoundsChange: ((CGRect) -> Void)?
    var onInlineLayoutChange: (() -> Void)?
    var onShortsLayoutChange: (() -> Void)?

    private var pendingStageSize: CGSize?
    private var pendingInlineLayout = false
    private var pendingShortsLayout = false
    private var notificationScheduled = false

    init(player: PlayerController) {
        self.player = player
        let surface = PlayerSurfaceNSView()
        surface.isActiveLayer = true
        surface.onPiPControllerReady = { [weak player] controller in
            player?.attachPiPController(controller)
        }
        self.surface = surface
        player.onPiPAnchorLayerReleased = { [weak self] layer in
            MainActor.assumeIsolated {
                guard let self, layer === self.surface.playerLayer else { return }
                self.surface.reattachPlayerLayerIfNeeded()
                if self.watchSurfaceEnabled {
                    if self.surface.playerLayer.player == nil {
                        self.surface.playerLayer.player = self.player.player
                    }
                    self.surface.registerPiPController()
                }
            }
        }
    }

    // MARK: Portal registration

    func registerStage(_ view: PlayerPortalContainerView) {
        stageContainer = view
        view.owner = self
    }

    func unregisterStage(_ view: PlayerPortalContainerView) {
        if stageContainer === view {
            stageContainer = nil
            if surface.superview === view {
                surface.removeFromSuperview()
                surface.isHidden = true
            }
        }
    }

    func registerInline(_ view: PlayerPortalContainerView) {
        let changed = inlineContainer !== view
        inlineContainer = view
        view.owner = self
        if changed {
            pendingInlineLayout = true
            scheduleNotification()
        }
    }

    func unregisterInline(_ view: PlayerPortalContainerView) {
        guard inlineContainer === view else { return }
        inlineContainer = nil
        if surface.superview === view {
            surface.removeFromSuperview()
            surface.isHidden = true
        }
    }

    func updateInlineCorners(_ corners: PlayerCornerRadii) {
        guard inlineCorners != corners else { return }
        inlineCorners = corners
        if surface.superview === inlineContainer {
            surface.applyCorners(corners)
        }
        // The measured inline anchor carries these corners. A corner change
        // (for example entering full-screen theater) can arrive after the
        // portal's layout pass, so notify the coordinator again to re-sync an
        // in-flight target instead of letting it keep stale corner radii.
        pendingInlineLayout = true
        scheduleNotification()
    }

    func registerShorts(_ view: PlayerPortalContainerView) {
        let changed = shortsContainer !== view
        shortsContainer = view
        view.owner = self
        if changed {
            pendingShortsLayout = true
            scheduleNotification()
        }
    }

    func unregisterShorts(_ view: PlayerPortalContainerView) {
        guard shortsContainer === view else { return }
        shortsContainer = nil
        if surface.superview === view {
            surface.removeFromSuperview()
            surface.isHidden = true
        }
    }

    func portalDidLayout(_ view: PlayerPortalContainerView) {
        if view === stageContainer {
            pendingStageSize = view.bounds.size
            scheduleNotification()
        } else if view === inlineContainer {
            // A layout-branch swap (regular watch <-> theater, window resize)
            // replaces the inline container. Reparent the surface immediately
            // here so the new container never displays an empty frame.
            if desiredHost == .inline,
               view.window != nil,
               view.bounds.width > 1, view.bounds.height > 1,
               surface.superview !== view {
                _ = activateInline()
            }
            pendingInlineLayout = true
            scheduleNotification()
        } else if view === shortsContainer {
            if desiredHost == .shorts,
               view.window != nil,
               view.bounds.width > 1, view.bounds.height > 1,
               surface.superview !== view {
                _ = activateShorts()
            }
            pendingShortsLayout = true
            scheduleNotification()
        }
    }

    private func scheduleNotification() {
        guard !notificationScheduled else { return }
        notificationScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.flushNotifications()
            }
        }
    }

    private func flushNotifications() {
        notificationScheduled = false
        if let size = pendingStageSize {
            pendingStageSize = nil
            onStageBoundsChange?(CGRect(origin: .zero, size: size))
        }
        if pendingInlineLayout {
            pendingInlineLayout = false
            onInlineLayoutChange?()
        }
        if pendingShortsLayout {
            pendingShortsLayout = false
            onShortsLayoutChange?()
        }
    }

    // MARK: Surface state

    var stageSize: CGSize {
        stageContainer?.bounds.size ?? .zero
    }

    var hasInlinePortal: Bool {
        guard let inlineContainer else { return false }
        return inlineContainer.window != nil && inlineContainer.bounds.width > 1 && inlineContainer.bounds.height > 1
    }

    var hasShortsPortal: Bool {
        guard let shortsContainer else { return false }
        return shortsContainer.window != nil && shortsContainer.bounds.width > 1 && shortsContainer.bounds.height > 1
    }

    var isSurfaceInline: Bool {
        guard let inlineContainer else { return false }
        return surface.superview === inlineContainer
    }

    /// Latest inline player frame measured synchronously in AppKit window
    /// coordinates and converted into the flipped stage container. This avoids
    /// one-frame lag from SwiftUI geometry reports during scrolling.
    func inlineAnchor() -> PlayerSurfaceRect? {
        guard let inline = inlineContainer, let stage = stageContainer,
              inline.window != nil, stage.window != nil,
              inline.window === stage.window,
              inline.bounds.width > 1, inline.bounds.height > 1 else { return nil }
        let rectInWindow = inline.convert(inline.bounds, to: nil)
        let rectInStage = stage.convert(rectInWindow, from: nil)
        guard rectInStage.width > 1, rectInStage.height > 1 else { return nil }
        let visible = PlayerStageGeometry.visibleAnchorRect(rectInStage, in: stage.bounds)
        return PlayerSurfaceRect(rect: visible, corners: inlineCorners)
    }

    /// Latest Shorts card frame expressed in stage coordinates so minimizing
    /// out of Shorts uses the same measured morph as the watch page.
    func shortsAnchor() -> PlayerSurfaceRect? {
        guard let shorts = shortsContainer, let stage = stageContainer,
              shorts.window != nil, stage.window != nil,
              shorts.window === stage.window,
              shorts.bounds.width > 1, shorts.bounds.height > 1 else { return nil }
        let rectInWindow = shorts.convert(shorts.bounds, to: nil)
        let rectInStage = stage.convert(rectInWindow, from: nil)
        guard rectInStage.width > 1, rectInStage.height > 1 else { return nil }
        let visible = PlayerStageGeometry.visibleAnchorRect(rectInStage, in: stage.bounds)
        return PlayerSurfaceRect(
            rect: visible,
            corners: .uniform(PlayerStageGeometry.shortsCornerRadius)
        )
    }

    private func setWatchSurfaceEnabled(_ enabled: Bool) {
        if watchSurfaceEnabled == enabled {
            if enabled {
                if surface.playerLayer.player == nil {
                    surface.playerLayer.player = player.player
                }
                surface.registerPiPController()
            }
            return
        }
        watchSurfaceEnabled = enabled
        surface.isActiveLayer = enabled
        surface.playerLayer.player = enabled ? player.player : nil
        if enabled {
            surface.registerPiPController()
        }
    }

    @discardableResult
    func activateInline() -> Bool {
        desiredHost = .inline
        guard let inline = inlineContainer, inline.window != nil,
              inline.bounds.width > 1, inline.bounds.height > 1 else {
            surface.isHidden = true
            return false
        }
        setWatchSurfaceEnabled(true)
        surface.isHidden = false
        surface.alphaValue = 1
        if surface.superview !== inline {
            surface.removeFromSuperview()
            inline.addSubview(surface)
        }
        surface.autoresizingMask = [.width, .height]
        surface.frame = inline.bounds
        surface.applyCorners(inlineCorners)
        surface.layoutNow()
        return true
    }

    @discardableResult
    func activateShorts() -> Bool {
        desiredHost = .shorts
        guard let shorts = shortsContainer, shorts.window != nil,
              shorts.bounds.width > 1, shorts.bounds.height > 1 else {
            surface.isHidden = true
            return false
        }
        setWatchSurfaceEnabled(true)
        surface.isHidden = false
        surface.alphaValue = 1
        if surface.superview !== shorts {
            surface.removeFromSuperview()
            shorts.addSubview(surface)
        }
        surface.autoresizingMask = [.width, .height]
        surface.frame = shorts.bounds
        surface.applyCorners(.uniform(PlayerStageGeometry.shortsCornerRadius))
        surface.layoutNow()
        return true
    }

    @discardableResult
    func activateStage() -> Bool {
        desiredHost = .stage
        guard let stage = stageContainer else { return false }
        setWatchSurfaceEnabled(true)
        surface.isHidden = false
        if surface.superview !== stage {
            surface.removeFromSuperview()
            stage.addSubview(surface)
        }
        surface.autoresizingMask = []
        return true
    }

    func applyStageGeometry(_ geometry: PlayerSurfaceRect, alpha: CGFloat) {
        guard let stage = stageContainer, surface.superview === stage else { return }
        surface.isHidden = false
        surface.applyStageGeometry(geometry, alpha: alpha)
    }

    func hideSurface() {
        desiredHost = .hidden
        surface.isHidden = true
        surface.alphaValue = 1
    }

    func windowWillClose() {
        setWatchSurfaceEnabled(false)
        hideSurface()
    }
}

/// Full-stage, hit-test-transparent portal for the shared player surface.
/// Also acts as the coordinate reference for the stage overlay.
struct PlayerStagePortalView: NSViewRepresentable {
    let owner: PlayerSurfaceOwner

    func makeCoordinator() -> Coordinator { Coordinator(owner: owner) }

    func makeNSView(context: Context) -> PlayerPortalContainerView {
        let view = PlayerPortalContainerView(role: .stage, owner: owner)
        owner.registerStage(view)
        return view
    }

    func updateNSView(_ nsView: PlayerPortalContainerView, context: Context) {
        context.coordinator.owner = owner
        nsView.owner = owner
    }

    static func dismantleNSView(_ nsView: PlayerPortalContainerView, coordinator: Coordinator) {
        coordinator.owner?.unregisterStage(nsView)
    }

    @MainActor
    final class Coordinator {
        weak var owner: PlayerSurfaceOwner?

        init(owner: PlayerSurfaceOwner) {
            self.owner = owner
        }
    }
}

/// Inline portal placed in the watch page's 16:9 player shell.
struct PlayerInlinePortalView: NSViewRepresentable {
    let owner: PlayerSurfaceOwner
    let corners: PlayerCornerRadii

    func makeCoordinator() -> Coordinator { Coordinator(owner: owner) }

    func makeNSView(context: Context) -> PlayerPortalContainerView {
        let view = PlayerPortalContainerView(role: .inline, owner: owner)
        owner.registerInline(view)
        owner.updateInlineCorners(corners)
        return view
    }

    func updateNSView(_ nsView: PlayerPortalContainerView, context: Context) {
        context.coordinator.owner = owner
        nsView.owner = owner
        // Only the container currently owning the inline slot may update the
        // shared corner style. An outgoing portal from a previous layout
        // branch must never re-register itself or overwrite theater corners.
        if owner.inlineContainer === nsView {
            owner.updateInlineCorners(corners)
        }
    }

    static func dismantleNSView(_ nsView: PlayerPortalContainerView, coordinator: Coordinator) {
        coordinator.owner?.unregisterInline(nsView)
    }

    @MainActor
    final class Coordinator {
        weak var owner: PlayerSurfaceOwner?

        init(owner: PlayerSurfaceOwner) {
            self.owner = owner
        }
    }
}

/// Portal placed behind the SwiftUI chrome in each Shorts card.
struct PlayerShortsPortalView: NSViewRepresentable {
    let owner: PlayerSurfaceOwner

    func makeCoordinator() -> Coordinator { Coordinator(owner: owner) }

    func makeNSView(context: Context) -> PlayerPortalContainerView {
        let view = PlayerPortalContainerView(role: .shorts, owner: owner)
        owner.registerShorts(view)
        return view
    }

    func updateNSView(_ nsView: PlayerPortalContainerView, context: Context) {
        context.coordinator.owner = owner
        nsView.owner = owner
    }

    static func dismantleNSView(_ nsView: PlayerPortalContainerView, coordinator: Coordinator) {
        coordinator.owner?.unregisterShorts(nsView)
    }

    @MainActor
    final class Coordinator {
        weak var owner: PlayerSurfaceOwner?

        init(owner: PlayerSurfaceOwner) {
            self.owner = owner
        }
    }
}
