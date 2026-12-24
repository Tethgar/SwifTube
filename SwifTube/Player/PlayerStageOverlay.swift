import SwiftUI

/// Root-level stage that hosts the single persistent player surface, the
/// floating mini chrome, and the watch-player fullscreen chrome. The portal
/// view itself is hit-test transparent; interactions are handled by the SwiftUI
/// chrome layered above it or by the route content underneath.
struct PlayerStageOverlay: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        let presentation = app.playerPresentation
        ZStack(alignment: .topLeading) {
            if presentation.isFullscreenBackdropVisible {
                Color.black
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(presentation.fullscreenBackdropOpacity)
                    .allowsHitTesting(false)
            }

            if let surface = presentation.currentRect,
               presentation.shadowWeight > 0.001,
               presentation.fullscreenBackdropOpacity <= 0.001 {
                PlayerHeroShadow(
                    corners: surface.corners,
                    weight: presentation.shadowWeight
                )
                .frame(
                    width: max(0, surface.rect.width),
                    height: max(0, surface.rect.height)
                )
                .position(x: surface.rect.midX, y: surface.rect.midY)
                .allowsHitTesting(false)
            }

            PlayerStagePortalView(owner: app.playerSurfaceOwner)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if presentation.isFullscreenChromeVisible {
                PlayerChrome(
                    player: app.player,
                    showTheaterButton: false,
                    isTheater: false,
                    onToggleTheater: nil,
                    showFullscreenButton: true,
                    isFullscreen: true,
                    onToggleFullscreen: { app.isFullscreenPlayer = false },
                    onMiniPlayer: { app.enterMiniPlayer() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(presentation.fullscreenChromeOpacity)
                .allowsHitTesting(presentation.isFullscreenChromeHitTestingEnabled)
                .background(
                    KeyMonitorView { event in
                        handleWatchKey(event, app: app, isOverlay: true)
                    }
                )
            }

            if let surface = presentation.currentRect,
               presentation.miniChromeOpacity > 0.001 {
                let stageSize = app.playerSurfaceOwner.stageSize
                let base = PlayerStageGeometry.miniRect(
                    in: CGRect(origin: .zero, size: stageSize)
                )
                if base.rect.width > 1, base.rect.height > 1 {
                    let scaleX = max(0.01, surface.rect.width / base.rect.width)
                    let scaleY = max(0.01, surface.rect.height / base.rect.height)
                    MiniPlayerView()
                        .frame(width: base.rect.width, height: base.rect.height)
                        .scaleEffect(x: scaleX, y: scaleY, anchor: .topLeading)
                        .position(
                            x: surface.rect.minX + base.rect.width / 2,
                            y: surface.rect.minY + base.rect.height / 2
                        )
                        .opacity(presentation.miniChromeOpacity)
                        .allowsHitTesting(presentation.isMiniChromeHitTestingEnabled)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .tint(.white)
    }
}

private struct PlayerHeroShadow: View {
    let corners: PlayerCornerRadii
    let weight: Double

    var body: some View {
        UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: corners.topLeading,
                bottomLeading: corners.bottomLeading,
                bottomTrailing: corners.bottomTrailing,
                topTrailing: corners.topTrailing
            ),
            style: .continuous
        )
        .fill(Color.black.opacity(weight))
        .shadow(
            color: .black.opacity(0.55 * weight),
            radius: 22,
            x: 0,
            y: 10
        )
    }
}
