import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Owns the in-flight presentation state for the single shared player surface:
/// inline, fullscreen, floating mini player, gesture tracking, and spring
/// transitions. Navigation remains in `AppState`; this coordinator only drives
/// geometry, chrome opacity, and the spring driver.
@MainActor
@Observable
final class PlayerPresentationCoordinator {
    enum Phase: Equatable {
        case hidden
        case inline
        case shorts
        case fullscreen
        case trackingMinimize(PlayerTransitionTrigger)
        case settlingMinimize(PlayerTransitionTrigger, committed: Bool)
        case mini
        case trackingRestore(PlayerTransitionTrigger)
        case awaitingRestoreAnchor(PlayerTransitionTrigger)
        case settlingRestore(PlayerTransitionTrigger)
        case settlingRestoreCancel(PlayerTransitionTrigger)
        case awaitingTheaterAnchor
        case settlingTheater
        case closing
    }

    private(set) var phase: Phase = .hidden
    private(set) var currentRect: PlayerSurfaceRect?
    private(set) var miniChromeOpacity: Double = 0
    private(set) var inlineChromeOpacity: Double = 1
    private(set) var shadowWeight: Double = 0
    private(set) var surfaceOpacity: Double = 1
    private(set) var fullscreenChromeOpacity: Double = 0
    private(set) var fullscreenBackdropOpacity: Double = 0

    @ObservationIgnored private weak var app: AppState?
    @ObservationIgnored private weak var owner: PlayerSurfaceOwner?

    @ObservationIgnored private var stageSize: CGSize = .zero
    @ObservationIgnored private var transitionSource: PlayerSurfaceRect?
    @ObservationIgnored private var transitionTarget: PlayerSurfaceRect?
    @ObservationIgnored private var transitionProgress: Double = 0
    @ObservationIgnored private var minimizeOriginWasFullscreen = false
    @ObservationIgnored private var watchPullConfirmation = WatchPullConfirmationGate()
    @ObservationIgnored private var trackingPullRequiresConfirmation = false

    @ObservationIgnored private var spring: PlayerSpringSolver?
    @ObservationIgnored nonisolated(unsafe) private var springTimer: Timer?
    @ObservationIgnored private var springLastTick: CFTimeInterval = 0
    @ObservationIgnored private var springCompletion: (@MainActor () -> Void)?

    @ObservationIgnored private var pendingRestoreSource: PlayerSurfaceRect?
    @ObservationIgnored private var pendingRestorePeekAmount: Double = 0
    @ObservationIgnored private var pendingRestoreInitialVelocity: Double = 0
    @ObservationIgnored private var pendingRestoreSpec: PlayerSpringSpec = .programmaticRestore
    @ObservationIgnored private var awaitingGeneration = 0
    @ObservationIgnored private var anchorTimeoutTask: Task<Void, Never>?

    @ObservationIgnored private var closeCompletion: (@MainActor () -> Void)?
    @ObservationIgnored private var inlineRetryScheduled = false
    @ObservationIgnored private var inlineRetryAttempts = 0
    @ObservationIgnored private var shortsRetryScheduled = false
    @ObservationIgnored private var shortsRetryAttempts = 0

    // MARK: Derived state

    var isInlineChromeHitTestingEnabled: Bool {
        switch phase {
        case .inline:
            return true
        case .trackingMinimize:
            return true
        default:
            return false
        }
    }

    var isMiniChromeHitTestingEnabled: Bool {
        switch phase {
        case .mini, .trackingRestore:
            return true
        default:
            return false
        }
    }

    var isMiniGestureEnabled: Bool {
        switch phase {
        case .mini, .trackingRestore:
            return true
        default:
            return false
        }
    }

    var isFullscreenChromeVisible: Bool {
        fullscreenChromeOpacity > 0.001
            || (minimizeOriginWasFullscreen && isTrackingMinimize)
    }

    var isFullscreenBackdropVisible: Bool {
        fullscreenBackdropOpacity > 0.001
    }

    var isFullscreenChromeHitTestingEnabled: Bool {
        phase == .fullscreen || (minimizeOriginWasFullscreen && isTrackingMinimize)
    }

    var isClosing: Bool {
        phase == .closing
    }

    var isMiniSettled: Bool {
        phase == .mini
    }

    var isRestoringFromMini: Bool {
        switch phase {
        case .awaitingRestoreAnchor, .settlingRestore:
            return true
        default:
            return false
        }
    }

    var isTrackingMinimize: Bool {
        if case .trackingMinimize = phase { return true }
        return false
    }

    // MARK: Binding

    func bind(app: AppState, owner: PlayerSurfaceOwner) {
        self.app = app
        self.owner = owner
        owner.onStageBoundsChange = { [weak self] rect in
            self?.stageBoundsChanged(rect)
        }
        owner.onInlineLayoutChange = { [weak self] in
            self?.inlinePortalDidLayout()
        }
        owner.onShortsLayoutChange = { [weak self] in
            self?.shortsPortalDidLayout()
        }
    }

    // MARK: Geometry helpers

    private var effectiveStageSize: CGSize {
        if stageSize.width > 1, stageSize.height > 1 { return stageSize }
        if let size = owner?.stageSize, size.width > 1, size.height > 1 { return size }
        return stageSize
    }

    private func optionalMiniRect() -> PlayerSurfaceRect? {
        let size = effectiveStageSize
        guard size.width > 1, size.height > 1 else { return nil }
        return PlayerStageGeometry.miniRect(in: CGRect(origin: .zero, size: size))
    }

    private func miniRectNow() -> PlayerSurfaceRect {
        guard let mini = optionalMiniRect() else {
            return PlayerSurfaceRect(rect: .zero, corners: .uniform(PlayerStageGeometry.miniCornerRadius))
        }
        return mini
    }

    private var reduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func smoothstep(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func minimizeMiniChrome(_ progress: Double) -> Double {
        smoothstep((progress - 0.78) / 0.22)
    }

    private func minimizeInlineChrome(_ progress: Double) -> Double {
        1 - smoothstep(progress / 0.20)
    }

    private func minimizeShadow(_ progress: Double) -> Double {
        smoothstep((progress - 0.55) / 0.45)
    }

    private func restoreMiniChrome(_ progress: Double) -> Double {
        1 - smoothstep(progress / 0.22)
    }

    private func restoreInlineChrome(_ progress: Double) -> Double {
        smoothstep((progress - 0.78) / 0.22)
    }

    private func restoreShadow(_ progress: Double) -> Double {
        1 - smoothstep(progress / 0.45)
    }

    private func applyHero(_ rect: PlayerSurfaceRect,
                           miniChrome: Double,
                           inlineChrome: Double,
                           shadow: Double,
                           surfaceAlpha: Double = 1) {
        currentRect = rect
        miniChromeOpacity = min(max(miniChrome, 0), 1)
        inlineChromeOpacity = min(max(inlineChrome, 0), 1)
        shadowWeight = min(max(shadow, 0), 1)
        surfaceOpacity = min(max(surfaceAlpha, 0), 1)
        owner?.applyStageGeometry(rect, alpha: CGFloat(surfaceOpacity))
    }

    // MARK: Stage bounds and inline portal

    func stageBoundsChanged(_ rect: CGRect) {
        let size = rect.size
        guard size.width > 1, size.height > 1, size != stageSize else { return }
        stageSize = size
        switch phase {
        case .mini:
            let mini = miniRectNow()
            applyHero(mini, miniChrome: 1, inlineChrome: 0, shadow: 1)
        case .trackingMinimize, .settlingMinimize:
            transitionTarget = miniRectNow()
            applyMinimizeProgress(transitionProgress)
        case .trackingRestore, .settlingRestoreCancel:
            applyRestorePeekProgress(transitionProgress)
        case .awaitingRestoreAnchor:
            let mini = miniRectNow()
            let source = PlayerStageGeometry.peekRect(from: mini, amount: pendingRestorePeekAmount)
            pendingRestoreSource = source
            currentRect = source
            miniChromeOpacity = 1
            inlineChromeOpacity = 0
            shadowWeight = 1
            surfaceOpacity = 1
            owner?.applyStageGeometry(source, alpha: 1)
        case .settlingRestore:
            if let anchor = owner?.inlineAnchor() {
                transitionTarget = anchor
                applyRestoreFlightProgress(transitionProgress)
            }
        case .fullscreen:
            let full = PlayerStageGeometry.fullscreenRect(in: CGRect(origin: .zero, size: size))
            owner?.activateStage()
            owner?.applyStageGeometry(full, alpha: 1)
            sceneGeometryUpdate(full)
        case .awaitingTheaterAnchor:
            break
        case .settlingTheater:
            if let anchor = owner?.inlineAnchor(), anchor != transitionTarget {
                transitionTarget = anchor
                applyTheaterProgress(transitionProgress)
            }
        case .closing:
            applyCloseProgress(transitionProgress)
        case .hidden, .inline, .shorts:
            break
        }
    }

    private func sceneGeometryUpdate(_ rect: PlayerSurfaceRect) {
        currentRect = rect
        miniChromeOpacity = 0
        inlineChromeOpacity = 0
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 1
        fullscreenBackdropOpacity = 1
        owner?.applyStageGeometry(rect, alpha: 1)
    }

    func inlinePortalDidLayout() {
        inlineRetryAttempts = 0
        activateInlinePass()
    }

    private func activateInlinePass() {
        guard let owner else { return }
        switch phase {
        case .hidden:
            guard app?.route.isWatchRoute == true else { return }
            if owner.hasInlinePortal {
                if activateInlineFromPortal() {
                    inlineRetryAttempts = 0
                } else {
                    scheduleInlineActivationRetry()
                }
            } else {
                scheduleInlineActivationRetry()
            }
        case .inline:
            guard app?.route.isWatchRoute == true else { return }
            if owner.hasInlinePortal {
                if owner.activateInline() {
                    inlineRetryAttempts = 0
                } else {
                    scheduleInlineActivationRetry()
                }
            } else {
                scheduleInlineActivationRetry()
            }
        case .awaitingRestoreAnchor:
            if let anchor = owner.inlineAnchor() {
                inlineRetryAttempts = 0
                beginRestoreFlight(to: anchor)
            } else {
                scheduleInlineActivationRetry()
            }
        case .settlingRestore:
            if let anchor = owner.inlineAnchor(), anchor != transitionTarget {
                transitionTarget = anchor
                applyRestoreFlightProgress(transitionProgress)
            }
        case .awaitingTheaterAnchor:
            if let anchor = owner.inlineAnchor() {
                inlineRetryAttempts = 0
                beginTheaterFlight(to: anchor)
            } else {
                scheduleInlineActivationRetry()
            }
        case .settlingTheater:
            if let anchor = owner.inlineAnchor(), anchor != transitionTarget {
                transitionTarget = anchor
                applyTheaterProgress(transitionProgress)
            }
        case .mini, .closing:
            // If a Watch page is mounted while the coordinator still thinks
            // the player is docked or closing (for example navigation during
            // the 0.22 s close animation), the inline portal is authoritative:
            // cancel the stale presentation and hand the surface back.
            if app?.route.isWatchRoute == true, owner.hasInlinePortal {
                _ = activateInlineFromPortal()
            }
        case .settlingMinimize:
            if case .settlingMinimize(_, true) = phase,
               app?.route.isWatchRoute == true,
               owner.hasInlinePortal {
                _ = activateInlineFromPortal()
            }
        default:
            break
        }
    }

    private func scheduleInlineActivationRetry() {
        guard inlineRetryAttempts < 8, !inlineRetryScheduled else { return }
        inlineRetryAttempts += 1
        inlineRetryScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.inlineRetryScheduled = false
            self.activateInlinePass()
        }
    }

    func notifyInlinePortalReady() {
        inlinePortalDidLayout()
    }

    func shortsPortalDidLayout() {
        shortsRetryAttempts = 0
        activateShortsPass()
    }

    private func activateShortsPass() {
        guard let owner else { return }
        switch phase {
        case .hidden:
            guard app?.route.isShortsRoute == true else { return }
            if owner.hasShortsPortal {
                if activateShortsFromPortal() {
                    shortsRetryAttempts = 0
                } else {
                    scheduleShortsActivationRetry()
                }
            } else {
                scheduleShortsActivationRetry()
            }
        case .shorts:
            guard app?.route.isShortsRoute == true else { return }
            if owner.hasShortsPortal {
                if owner.activateShorts() {
                    shortsRetryAttempts = 0
                } else {
                    scheduleShortsActivationRetry()
                }
            } else {
                scheduleShortsActivationRetry()
            }
        default:
            break
        }
    }

    private func scheduleShortsActivationRetry() {
        guard shortsRetryAttempts < 8, !shortsRetryScheduled else { return }
        shortsRetryAttempts += 1
        shortsRetryScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.shortsRetryScheduled = false
            self.activateShortsPass()
        }
    }

    func notifyShortsPortalReady() {
        shortsPortalDidLayout()
    }

    @discardableResult
    private func activateShortsFromPortal() -> Bool {
        guard let owner, owner.hasShortsPortal, app?.route.isShortsRoute == true else { return false }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        closeCompletion = nil
        pendingRestoreSource = nil
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        minimizeOriginWasFullscreen = false
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        let activated = owner.activateShorts()
        phase = activated ? .shorts : .hidden
        return activated
    }

    @discardableResult
    private func activateInlineFromPortal() -> Bool {
        guard let owner, owner.hasInlinePortal else { return false }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        closeCompletion = nil
        pendingRestoreSource = nil
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        minimizeOriginWasFullscreen = false
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        let activated = owner.activateInline()
        phase = activated ? .inline : .hidden
        return activated
    }

    // MARK: Route/state handoffs

    @discardableResult
    func enterFullscreen() -> Bool {
        guard phase == .inline || phase == .shorts, let owner else { return false }
        if app?.player.isPiPPresentationActive == true { return false }
        guard owner.activateStage() else { return false }
        stopSpring()
        cancelAnchorTimeout()
        watchPullConfirmation.cancel()
        trackingPullRequiresConfirmation = false
        let full = PlayerStageGeometry.fullscreenRect(in: CGRect(origin: .zero, size: effectiveStageSize))
        phase = .fullscreen
        sceneGeometryUpdate(full)
        return true
    }

    func exitFullscreen() {
        guard phase == .fullscreen else { return }
        let restored: Bool
        if app?.route.isShortsRoute == true {
            restored = activateShortsFromPortal()
        } else {
            restored = activateInlineFromPortal()
        }
        if !restored {
            resetToHidden(hideSurface: true)
        }
    }

    func leaveForShorts() {
        resetToHidden(hideSurface: true)
    }

    func leaveWatchWithoutMini() {
        resetToHidden(hideSurface: true)
    }

    /// Clears any armed "scroll up again" confirmation when the watch video
    /// or presentation changes so a single pull on the new page can't minimize.
    func cancelWatchPullConfirmation() {
        watchPullConfirmation.cancel()
        trackingPullRequiresConfirmation = false
    }

    func leaveForDifferentWatch() {
        resetToHidden(hideSurface: true)
    }

    private func resetToHidden(hideSurface: Bool) {
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        closeCompletion = nil
        pendingRestoreSource = nil
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        minimizeOriginWasFullscreen = false
        watchPullConfirmation.cancel()
        trackingPullRequiresConfirmation = false
        phase = .hidden
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        if hideSurface {
            owner?.hideSurface()
        }
    }

    func windowWillClose() {
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        closeCompletion = nil
        pendingRestoreSource = nil
        transitionSource = nil
        transitionTarget = nil
        minimizeOriginWasFullscreen = false
        watchPullConfirmation.cancel()
        trackingPullRequiresConfirmation = false
        phase = .hidden
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        owner?.windowWillClose()
    }

    // MARK: Minimize — programmatic

    @discardableResult
    func beginProgrammaticMinimize(trigger: PlayerTransitionTrigger = .programmatic) -> Bool {
        switch phase {
        case .inline, .fullscreen, .hidden, .shorts,
             .awaitingTheaterAnchor, .settlingTheater,
             .awaitingRestoreAnchor, .settlingRestore:
            break
        case .settlingMinimize(_, let committed) where !committed:
            break
        default:
            return false
        }
        guard let owner else { return false }
        // Never reparent or animate the layer while PiP owns the video. Auto
        // minimize already refuses while PiP is active; this also covers the
        // explicit button and gestures.
        if app?.player.isPiPPresentationActive == true { return false }
        let target = miniRectNow()
        var source: PlayerSurfaceRect?
        switch phase {
        case .fullscreen, .awaitingTheaterAnchor, .settlingTheater:
            source = currentRect
        case .inline:
            source = owner.inlineAnchor()
        case .shorts:
            source = owner.shortsAnchor()
        default:
            source = nil
        }
        let start = source ?? target
        let startedFromFullscreen = (phase == .fullscreen)
        guard owner.activateStage() else { return false }

        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        watchPullConfirmation.cancel()
        trackingPullRequiresConfirmation = false
        minimizeOriginWasFullscreen = startedFromFullscreen
        transitionSource = start
        transitionTarget = target
        transitionProgress = 0
        if reduceMotionEnabled {
            // Reduce Motion: dock immediately without a spatial flight.
            minimizeOriginWasFullscreen = false
            phase = .mini
            currentRect = target
            miniChromeOpacity = 1
            inlineChromeOpacity = 0
            shadowWeight = 1
            surfaceOpacity = 1
            fullscreenChromeOpacity = 0
            fullscreenBackdropOpacity = 0
            owner.applyStageGeometry(target, alpha: 1)
            return true
        }
        phase = .settlingMinimize(trigger, committed: true)
        applyMinimizeProgress(0)
        startSpring(from: 0, velocity: 0, to: 1, spec: .programmaticMinimize) { [weak self] in
            self?.finishMinimizeCommit()
        }
        return true
    }

    // MARK: Minimize — interactive

    @discardableResult
    func beginMinimizeGesture(trigger: PlayerTransitionTrigger,
                              pullRequiresConfirmation: Bool = false) -> Bool {
        let previousPhase = phase
        switch phase {
        case .inline, .fullscreen, .settlingMinimize(_, false):
            break
        default:
            return false
        }
        guard let owner else { return false }
        if app?.player.isPiPPresentationActive == true { return false }
        let target = miniRectNow()
        let source: PlayerSurfaceRect?
        switch previousPhase {
        case .fullscreen:
            source = currentRect
        case .settlingMinimize(_, false):
            source = currentRect ?? owner.inlineAnchor()
        default:
            source = owner.inlineAnchor()
        }
        guard let start = source, start.rect.width > 1, start.rect.height > 1 else { return false }
        guard owner.activateStage() else { return false }

        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        trackingPullRequiresConfirmation = (trigger == .pull && pullRequiresConfirmation)
        minimizeOriginWasFullscreen = (previousPhase == .fullscreen)
        transitionSource = start
        transitionTarget = target
        transitionProgress = 0
        phase = .trackingMinimize(trigger)
        applyMinimizeProgress(0)
        return true
    }

    func updateMinimizeGesture(progress: CGFloat, velocity: CGFloat = 0) {
        guard case .trackingMinimize = phase else { return }
        transitionProgress = Double(min(max(progress, 0), PlayerStageGeometry.progressLimit))
        applyMinimizeProgress(transitionProgress)
    }

    func endMinimizeGesture(_ release: PlayerGestureRelease) {
        guard case .trackingMinimize(let trigger) = phase else { return }
        let requiresConfirmation = trackingPullRequiresConfirmation
        trackingPullRequiresConfirmation = false
        let releaseProgress = Double(min(max(release.progress, 0), PlayerStageGeometry.progressLimit))
        let releaseVelocity = Double(release.velocity)
        transitionProgress = releaseProgress
        applyMinimizeProgress(releaseProgress)

        if release.shouldCommit {
            if trigger == .pull,
               !watchPullConfirmation.shouldMinimize(
                   at: CACurrentMediaTime(),
                   requiresConfirmation: requiresConfirmation
               ) {
                // The page just reached the top: arm the action, bounce back
                // with a hint, and let a second deliberate pull confirm.
                app?.showToast("Scroll up again to minimize", style: .info)
                cancelMinimizeFrom(
                    progress: releaseProgress,
                    velocity: releaseVelocity,
                    trigger: trigger
                )
                return
            }
            phase = .settlingMinimize(trigger, committed: true)
            startSpring(
                from: min(releaseProgress, 1),
                velocity: releaseVelocity,
                to: 1,
                spec: .minimizeRelease
            ) { [weak self] in
                self?.finishMinimizeCommit()
            }
            app?.commitMinimizeFromGestureNavigation()
        } else {
            cancelMinimizeFrom(
                progress: releaseProgress,
                velocity: releaseVelocity,
                trigger: trigger
            )
        }
    }

    func cancelMinimizeGesture() {
        guard case .trackingMinimize(let trigger) = phase else { return }
        trackingPullRequiresConfirmation = false
        cancelMinimizeFrom(
            progress: transitionProgress,
            velocity: 0,
            trigger: trigger
        )
    }

    private func cancelMinimizeFrom(progress: Double, velocity: Double, trigger: PlayerTransitionTrigger) {
        if progress <= 0.0005 {
            phase = .settlingMinimize(trigger, committed: false)
            transitionProgress = 0
            applyMinimizeProgress(0)
            finishMinimizeCancel()
            return
        }
        phase = .settlingMinimize(trigger, committed: false)
        transitionProgress = min(progress, 1)
        startSpring(
            from: min(progress, 1),
            velocity: velocity,
            to: 0,
            spec: .cancel
        ) { [weak self] in
            self?.finishMinimizeCancel()
        }
    }

    private func applyMinimizeProgress(_ progress: Double) {
        guard let source = transitionSource, let target = transitionTarget else { return }
        let t = min(max(progress, 0), 1)
        let rect = PlayerStageGeometry.interpolate(source, target, progress: t)
        let inlineChrome: Double
        if minimizeOriginWasFullscreen {
            let fade = 1 - smoothstep(progress / 0.20)
            fullscreenChromeOpacity = fade
            fullscreenBackdropOpacity = fade
            inlineChrome = 0
        } else {
            fullscreenChromeOpacity = 0
            fullscreenBackdropOpacity = 0
            inlineChrome = minimizeInlineChrome(progress)
        }
        applyHero(
            rect,
            miniChrome: minimizeMiniChrome(progress),
            inlineChrome: inlineChrome,
            shadow: minimizeShadow(progress)
        )
    }

    private func finishMinimizeCommit() {
        guard case .settlingMinimize(_, let committed) = phase, committed else { return }
        stopSpring()
        let target = transitionTarget ?? miniRectNow()
        minimizeOriginWasFullscreen = false
        watchPullConfirmation.cancel()
        trackingPullRequiresConfirmation = false
        phase = .mini
        currentRect = target
        miniChromeOpacity = 1
        inlineChromeOpacity = 0
        shadowWeight = 1
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        owner?.applyStageGeometry(target, alpha: 1)
    }

    private func finishMinimizeCancel() {
        guard case .settlingMinimize(_, let committed) = phase, !committed else { return }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        let wasFullscreen = minimizeOriginWasFullscreen
        minimizeOriginWasFullscreen = false
        trackingPullRequiresConfirmation = false
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        if wasFullscreen {
            let full = PlayerStageGeometry.fullscreenRect(in: CGRect(origin: .zero, size: effectiveStageSize))
            fullscreenChromeOpacity = 1
            fullscreenBackdropOpacity = 1
            miniChromeOpacity = 0
            inlineChromeOpacity = 0
            shadowWeight = 0
            surfaceOpacity = 1
            phase = .fullscreen
            currentRect = full
            owner?.activateStage()
            owner?.applyStageGeometry(full, alpha: 1)
            return
        }
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        if let owner, owner.hasInlinePortal {
            owner.activateInline()
            phase = .inline
        } else {
            owner?.hideSurface()
            phase = .hidden
        }
    }

    // MARK: Theater mode — measured inline ↔ theater morph

    /// Starts a measured morph between the normal in-page player and the
    /// theater-mode player. The caller toggles the layout state immediately
    /// after this returns true; the destination inline portal then reports its
    /// new anchor and the surface springs there from the captured source rect.
    @discardableResult
    func beginTheaterTransition() -> Bool {
        // Never reparent or animate the shared layer while Picture-in-Picture
        // owns the video. The stage flight would tear the PiP anchor out.
        if app?.player.isPiPPresentationActive == true { return false }
        switch phase {
        case .inline:
            // Reduce Motion: let the layout swap complete without a spatial
            // flight; the new inline portal attaches the surface directly.
            if reduceMotionEnabled {
                watchPullConfirmation.cancel()
                trackingPullRequiresConfirmation = false
                return true
            }
            guard let owner, let source = owner.inlineAnchor() else { return false }
            guard owner.activateStage() else { return false }
            stopSpring()
            cancelAnchorTimeout()
            awaitingGeneration += 1
            watchPullConfirmation.cancel()
            trackingPullRequiresConfirmation = false
            pendingRestoreSource = nil
            transitionSource = source
            transitionTarget = nil
            transitionProgress = 0
            phase = .awaitingTheaterAnchor
            currentRect = source
            miniChromeOpacity = 0
            inlineChromeOpacity = 0
            shadowWeight = 0
            surfaceOpacity = 1
            fullscreenChromeOpacity = 0
            fullscreenBackdropOpacity = 0
            owner.applyStageGeometry(source, alpha: 1)
            scheduleTheaterAnchorTimeout()
            return true
        case .awaitingTheaterAnchor, .settlingTheater:
            // Rapid re-toggle mid-flight: restart from the exact visible rect.
            guard let owner, let current = currentRect else { return false }
            stopSpring()
            cancelAnchorTimeout()
            awaitingGeneration += 1
            watchPullConfirmation.cancel()
            trackingPullRequiresConfirmation = false
            transitionSource = current
            transitionTarget = nil
            transitionProgress = 0
            phase = .awaitingTheaterAnchor
            miniChromeOpacity = 0
            inlineChromeOpacity = 0
            shadowWeight = 0
            surfaceOpacity = 1
            owner.applyStageGeometry(current, alpha: 1)
            scheduleTheaterAnchorTimeout()
            return true
        default:
            return false
        }
    }

    private func scheduleTheaterAnchorTimeout() {
        cancelAnchorTimeout()
        let generation = awaitingGeneration
        anchorTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self,
                  self.awaitingGeneration == generation,
                  case .awaitingTheaterAnchor = self.phase else { return }
            self.anchorTimeoutTask = nil
            self.theaterAnchorTimedOut()
        }
    }

    private func theaterAnchorTimedOut() {
        guard case .awaitingTheaterAnchor = phase else { return }
        if let anchor = owner?.inlineAnchor(), beginTheaterFlight(to: anchor) {
            return
        }
        // No measurable layout landed in time. Hand back to the inline slot
        // so the chrome can never remain hidden/unhittable in awaiting state.
        awaitingGeneration += 1
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        if let owner, owner.activateInline() {
            phase = .inline
        } else if app?.route.isWatchRoute == true {
            phase = .inline
            inlineRetryAttempts = 0
            scheduleInlineActivationRetry()
        } else {
            owner?.hideSurface()
            phase = .hidden
        }
    }

    @discardableResult
    private func beginTheaterFlight(to anchor: PlayerSurfaceRect) -> Bool {
        guard case .awaitingTheaterAnchor = phase,
              anchor.rect.width > 1, anchor.rect.height > 1 else { return false }
        awaitingGeneration += 1
        cancelAnchorTimeout()
        let source = transitionSource ?? currentRect ?? anchor
        transitionSource = source
        transitionTarget = anchor
        transitionProgress = 0
        phase = .settlingTheater
        applyTheaterProgress(0)
        startSpring(from: 0, velocity: 0, to: 1, spec: .theater) { [weak self] in
            self?.finishTheaterTransition()
        }
        return true
    }

    private func applyTheaterProgress(_ progress: Double) {
        guard let source = transitionSource, let target = transitionTarget else { return }
        let t = min(max(progress, 0), 1)
        let rect = PlayerStageGeometry.interpolate(source, target, progress: t)
        let chromeFade = smoothstep((t - 0.72) / 0.28)
        // A brief elevation under the resizing surface sells the slide/zoom.
        let shadow = sin(Double.pi * t) * 0.55
        applyHero(
            rect,
            miniChrome: 0,
            inlineChrome: chromeFade,
            shadow: shadow
        )
    }

    private func finishTheaterTransition() {
        guard case .settlingTheater = phase else { return }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        minimizeOriginWasFullscreen = false
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        if let owner, owner.activateInline() {
            phase = .inline
        } else if app?.route.isWatchRoute == true {
            phase = .inline
            inlineRetryAttempts = 0
            scheduleInlineActivationRetry()
        } else {
            owner?.hideSurface()
            phase = .hidden
        }
    }

    // MARK: Restore — interactive

    @discardableResult
    func beginRestoreGesture(trigger: PlayerTransitionTrigger) -> Bool {
        guard case .mini = phase, let mini = optionalMiniRect() else { return false }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        transitionSource = mini
        transitionTarget = nil
        transitionProgress = 0
        phase = .trackingRestore(trigger)
        applyRestorePeekProgress(0)
        return true
    }

    func updateRestoreGesture(progress: CGFloat, velocity: CGFloat = 0) {
        guard case .trackingRestore = phase else { return }
        transitionProgress = Double(min(max(progress, 0), PlayerStageGeometry.progressLimit))
        applyRestorePeekProgress(transitionProgress)
    }

    func endRestoreGesture(_ release: PlayerGestureRelease) {
        guard case .trackingRestore(let trigger) = phase else { return }
        let releaseProgress = Double(min(max(release.progress, 0), PlayerStageGeometry.progressLimit))
        transitionProgress = releaseProgress
        applyRestorePeekProgress(releaseProgress)

        if release.shouldCommit {
            let source = currentRect ?? miniRectNow()
            let peekAmount = Double(min(max(release.progress, 0), 1))
            beginAwaitingRestoreAnchor(
                trigger: trigger,
                source: source,
                peekAmount: peekAmount,
                initialVelocity: 0,
                spec: .restoreRelease
            )
            app?.commitRestoreFromGestureNavigation()
        } else {
            cancelRestoreFrom(
                progress: releaseProgress,
                velocity: Double(release.velocity),
                trigger: trigger
            )
        }
    }

    func cancelRestoreGesture() {
        guard case .trackingRestore(let trigger) = phase else { return }
        cancelRestoreFrom(progress: transitionProgress, velocity: 0, trigger: trigger)
    }

    private func cancelRestoreFrom(progress: Double, velocity: Double, trigger: PlayerTransitionTrigger) {
        if progress <= 0.0005 {
            phase = .settlingRestoreCancel(trigger)
            transitionProgress = 0
            applyRestorePeekProgress(0)
            finishRestoreCancel()
            return
        }
        phase = .settlingRestoreCancel(trigger)
        transitionProgress = min(progress, 1)
        startSpring(
            from: min(progress, 1),
            velocity: velocity,
            to: 0,
            spec: .cancel
        ) { [weak self] in
            self?.finishRestoreCancel()
        }
    }

    private func applyRestorePeekProgress(_ progress: Double) {
        let mini = miniRectNow()
        let amount = Double(min(max(progress, 0), 1))
        let rect = PlayerStageGeometry.peekRect(from: mini, amount: amount)
        applyHero(rect, miniChrome: 1, inlineChrome: 0, shadow: 1)
    }

    private func finishRestoreCancel() {
        guard case .settlingRestoreCancel = phase else { return }
        stopSpring()
        let mini = miniRectNow()
        phase = .mini
        transitionSource = mini
        transitionTarget = nil
        transitionProgress = 0
        applyHero(mini, miniChrome: 1, inlineChrome: 0, shadow: 1)
    }

    // MARK: Restore — programmatic and measured flight

    @discardableResult
    func beginProgrammaticRestore(trigger: PlayerTransitionTrigger = .programmatic) -> Bool {
        if case .mini = phase, let mini = optionalMiniRect() {
            beginAwaitingRestoreAnchor(
                trigger: trigger,
                source: mini,
                peekAmount: 0,
                initialVelocity: 0,
                spec: .programmaticRestore
            )
            return true
        }
        if case .settlingRestoreCancel = phase, let current = currentRect, optionalMiniRect() != nil {
            stopSpring()
            beginAwaitingRestoreAnchor(
                trigger: trigger,
                source: current,
                peekAmount: 1,
                initialVelocity: 0,
                spec: .programmaticRestore
            )
            return true
        }
        return false
    }

    private func beginAwaitingRestoreAnchor(trigger: PlayerTransitionTrigger,
                                            source: PlayerSurfaceRect,
                                            peekAmount: Double,
                                            initialVelocity: Double,
                                            spec: PlayerSpringSpec) {
        stopSpring()
        awaitingGeneration += 1
        let generation = awaitingGeneration
        cancelAnchorTimeout()
        phase = .awaitingRestoreAnchor(trigger)
        minimizeOriginWasFullscreen = false
        pendingRestoreSource = source
        pendingRestorePeekAmount = min(max(peekAmount, 0), 1)
        pendingRestoreInitialVelocity = initialVelocity
        pendingRestoreSpec = spec
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        currentRect = source
        miniChromeOpacity = 1
        inlineChromeOpacity = 0
        shadowWeight = 1
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        owner?.applyStageGeometry(source, alpha: 1)

        if let anchor = owner?.inlineAnchor() {
            beginRestoreFlight(to: anchor)
            return
        }

        anchorTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self,
                  self.awaitingGeneration == generation,
                  case .awaitingRestoreAnchor = self.phase else { return }
            self.anchorTimeoutTask = nil
            let size = self.effectiveStageSize
            guard size.width > 1, size.height > 1 else { return }
            let fallback = PlayerStageGeometry.fallbackInlineRect(
                in: CGRect(origin: .zero, size: size)
            )
            self.beginRestoreFlight(to: fallback)
        }
    }

    private func beginRestoreFlight(to anchor: PlayerSurfaceRect) {
        guard case .awaitingRestoreAnchor(let trigger) = phase,
              anchor.rect.width > 1, anchor.rect.height > 1 else { return }
        awaitingGeneration += 1
        cancelAnchorTimeout()
        if reduceMotionEnabled {
            // Reduce Motion: swap into the measured anchor immediately.
            pendingRestoreSource = nil
            transitionSource = nil
            transitionTarget = nil
            transitionProgress = 0
            currentRect = nil
            miniChromeOpacity = 0
            inlineChromeOpacity = 1
            shadowWeight = 0
            surfaceOpacity = 1
            if let owner, owner.hasInlinePortal {
                owner.activateInline()
                phase = .inline
            } else {
                owner?.hideSurface()
                phase = .hidden
            }
            return
        }
        let source = pendingRestoreSource ?? currentRect ?? anchor
        transitionSource = source
        transitionTarget = anchor
        transitionProgress = 0
        phase = .settlingRestore(trigger)
        applyRestoreFlightProgress(0)
        startSpring(
            from: 0,
            velocity: pendingRestoreInitialVelocity,
            to: 1,
            spec: pendingRestoreSpec
        ) { [weak self] in
            self?.finishRestoreFlight()
        }
    }

    private func applyRestoreFlightProgress(_ progress: Double) {
        guard let source = transitionSource, let target = transitionTarget else { return }
        let t = min(max(progress, 0), 1)
        let rect = PlayerStageGeometry.interpolate(source, target, progress: t)
        applyHero(
            rect,
            miniChrome: restoreMiniChrome(t),
            inlineChrome: restoreInlineChrome(t),
            shadow: restoreShadow(t)
        )
    }

    private func finishRestoreFlight() {
        guard case .settlingRestore = phase else { return }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        pendingRestoreSource = nil
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        if let owner, owner.hasInlinePortal {
            owner.activateInline()
            phase = .inline
        } else {
            owner?.hideSurface()
            phase = .hidden
        }
    }

    // MARK: Close mini

    func beginCloseMini(completion: @escaping @MainActor () -> Void) {
        guard case .mini = phase, let mini = optionalMiniRect() else {
            completion()
            return
        }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        if reduceMotionEnabled {
            phase = .hidden
            currentRect = nil
            miniChromeOpacity = 0
            inlineChromeOpacity = 1
            shadowWeight = 0
            surfaceOpacity = 1
            owner?.hideSurface()
            completion()
            return
        }
        closeCompletion = completion
        transitionSource = mini
        transitionTarget = PlayerStageGeometry.closeRect(from: mini, progress: 1)
        transitionProgress = 0
        phase = .closing
        applyCloseProgress(0)
        startSpring(from: 0, velocity: 0, to: 1, spec: .close) { [weak self] in
            self?.finishCloseMini()
        }
    }

    private func applyCloseProgress(_ progress: Double) {
        guard let source = transitionSource, let target = transitionTarget else { return }
        let p = min(max(progress, 0), 1)
        let rect = PlayerStageGeometry.interpolate(source, target, progress: p)
        applyHero(
            rect,
            miniChrome: 1 - p * 1.4,
            inlineChrome: 0,
            shadow: 1 - p,
            surfaceAlpha: 1 - p
        )
    }

    private func finishCloseMini() {
        guard case .closing = phase else { return }
        stopSpring()
        cancelAnchorTimeout()
        awaitingGeneration += 1
        let completion = closeCompletion
        closeCompletion = nil
        transitionSource = nil
        transitionTarget = nil
        transitionProgress = 0
        minimizeOriginWasFullscreen = false
        currentRect = nil
        miniChromeOpacity = 0
        inlineChromeOpacity = 1
        shadowWeight = 0
        surfaceOpacity = 1
        fullscreenChromeOpacity = 0
        fullscreenBackdropOpacity = 0
        owner?.hideSurface()
        phase = .hidden
        completion?()
    }

    // MARK: Spring driver

    private func startSpring(from position: Double,
                             velocity: Double,
                             to target: Double,
                             spec: PlayerSpringSpec,
                             completion: @escaping @MainActor () -> Void) {
        stopSpring()
        spring = PlayerSpringSolver(
            position: position,
            velocity: velocity,
            target: target,
            spec: spec
        )
        springCompletion = completion
        springLastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.springTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        springTimer = timer
    }

    private func stopSpring() {
        springTimer?.invalidate()
        springTimer = nil
        spring = nil
        springCompletion = nil
    }

    private func cancelAnchorTimeout() {
        anchorTimeoutTask?.cancel()
        anchorTimeoutTask = nil
    }

    private func springTick() {
        guard var solver = spring else { return }
        let now = CACurrentMediaTime()
        let dt = min(max(now - springLastTick, 0), 1.0 / 30.0)
        springLastTick = now
        let settled = solver.advance(by: dt)
        spring = solver
        applySpringProgress(solver.position)
        if settled {
            let completion = springCompletion
            stopSpring()
            completion?()
        }
    }

    private func applySpringProgress(_ progress: Double) {
        switch phase {
        case .settlingMinimize:
            transitionProgress = progress
            applyMinimizeProgress(progress)
        case .settlingRestore:
            transitionProgress = progress
            applyRestoreFlightProgress(progress)
        case .settlingRestoreCancel:
            transitionProgress = progress
            applyRestorePeekProgress(progress)
        case .settlingTheater:
            transitionProgress = progress
            applyTheaterProgress(progress)
        case .closing:
            transitionProgress = progress
            applyCloseProgress(progress)
        default:
            break
        }
    }

    deinit {
        springTimer?.invalidate()
        anchorTimeoutTask?.cancel()
    }
}
