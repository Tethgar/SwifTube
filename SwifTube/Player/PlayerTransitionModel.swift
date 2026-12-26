import CoreGraphics
import Foundation

/// Per-corner radii for the player surface. Regular and mini players are
/// uniform, but theater mode has square top corners and rounded bottom ones.
struct PlayerCornerRadii: Equatable, Sendable {
    var topLeading: CGFloat
    var topTrailing: CGFloat
    var bottomLeading: CGFloat
    var bottomTrailing: CGFloat

    static let zero = PlayerCornerRadii(
        topLeading: 0, topTrailing: 0, bottomLeading: 0, bottomTrailing: 0
    )

    static func uniform(_ radius: CGFloat) -> PlayerCornerRadii {
        PlayerCornerRadii(
            topLeading: radius, topTrailing: radius,
            bottomLeading: radius, bottomTrailing: radius
        )
    }

    static func theater(bottomRadius: CGFloat) -> PlayerCornerRadii {
        PlayerCornerRadii(
            topLeading: 0, topTrailing: 0,
            bottomLeading: bottomRadius, bottomTrailing: bottomRadius
        )
    }

    var isZero: Bool {
        topLeading <= 0.01 && topTrailing <= 0.01
            && bottomLeading <= 0.01 && bottomTrailing <= 0.01
    }

    func clamped(to rect: CGRect) -> PlayerCornerRadii {
        let limit = max(0, min(rect.width, rect.height) / 2)
        return PlayerCornerRadii(
            topLeading: min(max(0, topLeading), limit),
            topTrailing: min(max(0, topTrailing), limit),
            bottomLeading: min(max(0, bottomLeading), limit),
            bottomTrailing: min(max(0, bottomTrailing), limit)
        )
    }

    static func lerp(_ a: PlayerCornerRadii, _ b: PlayerCornerRadii, _ t: CGFloat) -> PlayerCornerRadii {
        let clamped = min(max(t, 0), 1)
        return PlayerCornerRadii(
            topLeading: a.topLeading + (b.topLeading - a.topLeading) * clamped,
            topTrailing: a.topTrailing + (b.topTrailing - a.topTrailing) * clamped,
            bottomLeading: a.bottomLeading + (b.bottomLeading - a.bottomLeading) * clamped,
            bottomTrailing: a.bottomTrailing + (b.bottomTrailing - a.bottomTrailing) * clamped
        )
    }

    /// Rounded rectangle path using SwiftUI's top-left coordinate convention.
    /// Pass `verticallyFlipped: true` for non-flipped AppKit/Quartz layers.
    func path(in rect: CGRect, verticallyFlipped: Bool = false) -> CGPath {
        let radii = clamped(to: rect)
        let path = CGMutablePath()

        path.move(to: CGPoint(x: rect.minX + radii.topLeading, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radii.topTrailing, y: rect.minY))
        if radii.topTrailing > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                tangent2End: CGPoint(x: rect.maxX, y: rect.minY + radii.topTrailing),
                radius: radii.topTrailing
            )
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radii.bottomTrailing))
        if radii.bottomTrailing > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.maxX - radii.bottomTrailing, y: rect.maxY),
                radius: radii.bottomTrailing
            )
        }
        path.addLine(to: CGPoint(x: rect.minX + radii.bottomLeading, y: rect.maxY))
        if radii.bottomLeading > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.minX, y: rect.maxY - radii.bottomLeading),
                radius: radii.bottomLeading
            )
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radii.topLeading))
        if radii.topLeading > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                tangent2End: CGPoint(x: rect.minX + radii.topLeading, y: rect.minY),
                radius: radii.topLeading
            )
        }
        path.closeSubpath()

        guard verticallyFlipped else { return path }
        var transform = CGAffineTransform(
            a: 1, b: 0, c: 0, d: -1,
            tx: 0, ty: rect.minY + rect.maxY
        )
        return path.copy(using: &transform) ?? path
    }
}

/// A player surface frame and its matching corner shape, expressed in the
/// stage container's top-left coordinate space.
struct PlayerSurfaceRect: Equatable, Sendable {
    var rect: CGRect
    var corners: PlayerCornerRadii

    init(rect: CGRect, corners: PlayerCornerRadii) {
        self.rect = rect
        self.corners = corners
    }

    static func uniform(_ rect: CGRect, cornerRadius: CGFloat) -> PlayerSurfaceRect {
        PlayerSurfaceRect(rect: rect, corners: .uniform(cornerRadius))
    }
}

enum PlayerTransitionTrigger: Equatable, Sendable {
    case programmatic
    case navigation
    case pull
    case miniScroll
    case fullscreen
    case close
}

enum PlayerTransitionDirection: Equatable, Sendable {
    case minimize
    case restore
}

/// Pure geometry for the single persistent player surface. All rects are in
/// the root stage's top-left coordinate space unless noted otherwise.
enum PlayerStageGeometry {
    static let miniInset: CGFloat = 18
    static let miniMaxWidth: CGFloat = 360
    static let miniCornerRadius: CGFloat = 13
    static let inlineCornerRadius: CGFloat = 14
    static let shortsCornerRadius: CGFloat = 18
    static let miniAspectRatio: CGFloat = 16.0 / 9.0
    static let progressLimit: CGFloat = 1.08
    static let peekScale: Double = 0.06
    static let peekLift: Double = 10
    static let closeScale: Double = 0.10

    static func miniRect(in stage: CGRect) -> PlayerSurfaceRect {
        let availableWidth = max(0, stage.width - miniInset * 2)
        let width = min(miniMaxWidth, availableWidth)
        let height = width / miniAspectRatio
        let rect = CGRect(
            x: stage.maxX - miniInset - width,
            y: stage.maxY - miniInset - height,
            width: width,
            height: height
        )
        return PlayerSurfaceRect(rect: rect, corners: .uniform(miniCornerRadius))
    }

    static func fullscreenRect(in stage: CGRect) -> PlayerSurfaceRect {
        PlayerSurfaceRect(rect: stage, corners: .zero)
    }

    static func interpolate(_ source: PlayerSurfaceRect,
                            _ target: PlayerSurfaceRect,
                            progress: Double) -> PlayerSurfaceRect {
        let t = CGFloat(min(max(progress, 0), 1))
        let a = source.rect
        let b = target.rect
        let rect = CGRect(
            x: a.minX + (b.minX - a.minX) * t,
            y: a.minY + (b.minY - a.minY) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t
        )
        return PlayerSurfaceRect(
            rect: rect,
            corners: .lerp(source.corners, target.corners, t)
        )
    }

    /// Small lift/grow preview while a mini-player restore gesture is being
    /// tracked, before the watch page (and therefore its measured target)
    /// exists.
    static func peekRect(from mini: PlayerSurfaceRect, amount: Double) -> PlayerSurfaceRect {
        let a = CGFloat(min(max(amount, 0), 1))
        let scale = 1 + CGFloat(peekScale) * a
        let width = mini.rect.width * scale
        let height = mini.rect.height * scale
        let lift = CGFloat(peekLift) * a
        let rect = CGRect(
            x: mini.rect.maxX - width,
            y: mini.rect.minY - (height - mini.rect.height) - lift,
            width: width,
            height: height
        )
        return PlayerSurfaceRect(rect: rect, corners: mini.corners)
    }

    static func closeRect(from mini: PlayerSurfaceRect, progress: Double) -> PlayerSurfaceRect {
        let t = CGFloat(min(max(progress, 0), 1))
        let scale = 1 - CGFloat(closeScale) * t
        let width = mini.rect.width * scale
        let height = mini.rect.height * scale
        let rect = CGRect(
            x: mini.rect.maxX - width,
            y: mini.rect.maxY - height,
            width: width,
            height: height
        )
        return PlayerSurfaceRect(rect: rect, corners: mini.corners)
    }

    /// Maps a raw gesture distance to transition progress with a capped
    /// rubber-band beyond the endpoint.
    static func rubberProgress(distance: CGFloat,
                               fullTravel: CGFloat,
                               limit: CGFloat = progressLimit) -> CGFloat {
        guard fullTravel > 0, distance.isFinite, distance > 0 else { return 0 }
        let raw = distance / fullTravel
        guard raw > 1 else { return raw }
        let excess = raw - 1
        return min(limit, 1 + excess / (1 + excess * 3))
    }

    /// Geometry used when a full watch player is scrolled mostly or entirely
    /// offscreen before minimizing. Fully offscreen players animate from a
    /// 16:9 proxy pinned to the nearest vertical edge instead of from an
    /// invisible rect outside the window.
    static func visibleAnchorRect(_ rect: CGRect, in stage: CGRect) -> CGRect {
        guard stage.width > 0, stage.height > 0, rect.width > 0, rect.height > 0 else { return rect }
        let intersection = rect.intersection(stage)
        let visible = !intersection.isNull && intersection.width > 1 && intersection.height > 1
        let visibleFraction = visible ? intersection.height / rect.height : 0
        if visible, visibleFraction >= 0.25 {
            return rect
        }

        let margin: CGFloat = 14
        let width = min(rect.width, max(0, stage.width - margin * 2))
        let height = width / miniAspectRatio
        guard width > 1, height > 1 else { return rect }
        let x = min(
            max(rect.midX - width / 2, stage.minX + margin),
            max(stage.minX + margin, stage.maxX - margin - width)
        )
        let y: CGFloat
        if rect.midY < stage.midY {
            y = stage.minY + margin
        } else {
            y = max(stage.minY + margin, stage.maxY - margin - height)
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Emergency restore endpoint if the destination watch page never reports
    /// an inline anchor (for example due to a very slow layout pass).
    static func fallbackInlineRect(in stage: CGRect) -> PlayerSurfaceRect {
        let margin: CGFloat = 14
        let top = TopBarView.minimalChromeAnchorHeight
        let availableWidth = max(0, stage.width - margin * 2)
        let availableHeight = max(0, stage.height - top - margin)
        var width = min(availableWidth, availableHeight * miniAspectRatio)
        if width <= 1 { width = max(0, availableWidth) }
        let height = width / miniAspectRatio
        let rect = CGRect(
            x: stage.minX + margin,
            y: stage.minY + top,
            width: width,
            height: height
        )
        return PlayerSurfaceRect(rect: rect, corners: .uniform(inlineCornerRadius))
    }
}

/// Damped spring configuration. `response` is the period of the undamped
/// oscillator (roughly how long the move takes) and `dampingFraction` controls
/// overshoot (1 = critically damped).
struct PlayerSpringSpec: Equatable, Sendable {
    let response: Double
    let dampingFraction: Double

    var stiffness: Double {
        let omega = 2 * Double.pi / max(response, 0.05)
        return omega * omega
    }

    var damping: Double {
        2 * max(dampingFraction, 0.01) * sqrt(stiffness)
    }

    static let programmaticMinimize = PlayerSpringSpec(response: 0.34, dampingFraction: 0.88)
    static let programmaticRestore = PlayerSpringSpec(response: 0.40, dampingFraction: 0.86)
    static let minimizeRelease = PlayerSpringSpec(response: 0.36, dampingFraction: 0.86)
    static let restoreRelease = PlayerSpringSpec(response: 0.40, dampingFraction: 0.84)
    static let cancel = PlayerSpringSpec(response: 0.30, dampingFraction: 0.92)
    static let close = PlayerSpringSpec(response: 0.22, dampingFraction: 0.90)
    static let theater = PlayerSpringSpec(response: 0.36, dampingFraction: 0.88)
}

/// Pure, deterministic damped-spring integrator. Sub-stepped so large frame
/// gaps cannot destabilize it.
struct PlayerSpringSolver: Equatable, Sendable {
    let spec: PlayerSpringSpec
    var position: Double
    var velocity: Double
    var target: Double
    private(set) var elapsed: Double = 0

    static let settlePositionTolerance: Double = 0.0008
    static let settleVelocityTolerance: Double = 0.01
    static let maximumDuration: Double = 1.2

    init(position: Double, velocity: Double, target: Double, spec: PlayerSpringSpec) {
        self.spec = spec
        self.position = position
        self.velocity = velocity
        self.target = target
    }

    var isSettled: Bool {
        abs(position - target) <= Self.settlePositionTolerance
            && abs(velocity) <= Self.settleVelocityTolerance
    }

    /// Advances by `dt` seconds. Returns true once the spring has settled.
    mutating func advance(by dt: TimeInterval) -> Bool {
        guard dt > 0 else { return isSettled }
        let clampedStep = min(dt, 1.0 / 20.0)
        elapsed += clampedStep
        var remaining = clampedStep
        let maxSubstep = 1.0 / 240.0
        let k = spec.stiffness
        let c = spec.damping

        while remaining > 0 {
            let h = min(maxSubstep, remaining)
            let acceleration = -k * (position - target) - c * velocity
            velocity += acceleration * h
            position += velocity * h
            remaining -= h
        }

        if isSettled || elapsed >= Self.maximumDuration {
            position = target
            velocity = 0
            return true
        }
        return false
    }
}

struct PlayerGestureRelease: Equatable, Sendable {
    let progress: CGFloat
    let velocity: CGFloat
    let projected: CGFloat
    let shouldCommit: Bool

    static let cancelled = PlayerGestureRelease(progress: 0, velocity: 0, projected: 0, shouldCommit: false)
}

/// Decides whether an upward pull needs the two-bump safeguard. It only does
/// right after the page reached the top (within the last half second), when a
/// continuing scroll/momentum could otherwise dock the player accidentally.
/// An idle page at the top minimizes on the first pull.
enum WatchPullTriggerPolicy {
    static let recentTopEntryWindow: TimeInterval = 0.5

    static func requiresConfirmation(topEntryTime: TimeInterval?,
                                     now: TimeInterval) -> Bool {
        guard let topEntryTime else { return false }
        let elapsed = now - topEntryTime
        return elapsed >= 0 && elapsed <= recentTopEntryWindow
    }
}

/// Requires two deliberate upward pull gestures on the Watch page before
/// minimizing when the top was just reached: the first arms the action for a
/// short window, the second confirms it. A pull from an idle top minimizes
/// immediately. Prevents an accidental scroll/bounce from docking the player.
struct WatchPullConfirmationGate: Equatable, Sendable {
    static let defaultWindow: TimeInterval = 3.0
    private(set) var armedUntil: TimeInterval?

    mutating func shouldMinimize(at time: TimeInterval,
                                 requiresConfirmation: Bool = true,
                                 window: TimeInterval = defaultWindow) -> Bool {
        if let armedUntil {
            if time <= armedUntil {
                self.armedUntil = nil
                return true
            }
            self.armedUntil = nil
        }
        guard requiresConfirmation else { return true }
        armedUntil = time + window
        return false
    }

    mutating func cancel() {
        armedUntil = nil
    }
}

/// Accumulates one continuous pull gesture into progress and release
/// velocity, then projects forward to decide whether to commit or cancel.
/// Raw distance always follows gesture travel toward the target endpoint.
struct PlayerGestureTracker: Equatable, Sendable {
    let fullTravel: CGFloat
    let activationDistance: CGFloat
    let commitThreshold: CGFloat
    let projectionHorizon: TimeInterval

    private(set) var isTracking = false
    private(set) var rawDistance: CGFloat = 0
    private(set) var progress: CGFloat = 0
    private(set) var velocity: CGFloat = 0
    private var previousRawDistance: CGFloat = 0
    private var lastTime: TimeInterval = 0
    private var hasSample = false

    init(fullTravel: CGFloat = 160,
         activationDistance: CGFloat = 4,
         commitThreshold: CGFloat = 0.45,
         projectionHorizon: TimeInterval = 0.14) {
        self.fullTravel = fullTravel
        self.activationDistance = activationDistance
        self.commitThreshold = commitThreshold
        self.projectionHorizon = projectionHorizon
    }

    var isActive: Bool {
        isTracking && rawDistance >= activationDistance
    }

    mutating func begin(at time: TimeInterval) {
        isTracking = true
        rawDistance = 0
        progress = 0
        velocity = 0
        previousRawDistance = 0
        lastTime = time
        hasSample = false
    }

    /// Updates with cumulative raw gesture distance. Returns whether the dead
    /// zone has been crossed and the gesture is actively driving the screen.
    @discardableResult
    mutating func update(rawDistance: CGFloat, at time: TimeInterval) -> Bool {
        guard isTracking else { return false }
        let distance = rawDistance.isFinite ? max(0, rawDistance) : 0
        self.rawDistance = distance
        progress = PlayerStageGeometry.rubberProgress(distance: distance, fullTravel: fullTravel)

        let dt = time - lastTime
        if !hasSample {
            hasSample = true
            previousRawDistance = distance
            lastTime = time
            velocity = 0
        } else if dt > 0.0005 {
            let rawInstant = (distance - previousRawDistance) / fullTravel / CGFloat(dt)
            let instantaneous = min(6, max(-6, rawInstant))
            // Light smoothing removes pointer jitter while keeping release
            // velocity responsive.
            velocity = velocity == 0 ? instantaneous : velocity * 0.55 + instantaneous * 0.45
            previousRawDistance = distance
            lastTime = time
        }
        return isActive
    }

    mutating func end(at time: TimeInterval) -> PlayerGestureRelease {
        guard isTracking else { return .cancelled }
        let timeSinceSample = time - lastTime
        let releaseVelocity: CGFloat = hasSample && timeSinceSample <= 0.12 ? velocity : 0
        let projected = progress + releaseVelocity * CGFloat(projectionHorizon)
        let release = PlayerGestureRelease(
            progress: progress,
            velocity: releaseVelocity,
            projected: projected,
            shouldCommit: isActive && projected >= commitThreshold
        )
        cancel()
        return release
    }

    mutating func cancel() {
        isTracking = false
        rawDistance = 0
        progress = 0
        velocity = 0
        previousRawDistance = 0
        lastTime = 0
        hasSample = false
    }
}
