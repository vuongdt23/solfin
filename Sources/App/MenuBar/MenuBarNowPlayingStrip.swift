import SwiftUI
import JellyfinKit

/// Compact "now playing" card: artwork, titles, scrubber and transport controls.
struct MenuBarNowPlayingStrip: View {
    @ObservedObject var nowPlaying: NowPlaying
    @State private var dragFraction: Double?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                PosterImage(url: nowPlaying.artworkURL)
                    .frame(width: 44, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(nowPlaying.itemName ?? "Now Playing")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).truncationMode(.tail)
                    if let subtitle = nowPlaying.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(SolfinDesign.Control.textMuted)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    if nowPlaying.isSeekable && nowPlaying.durationSeconds > 0 {
                        scrubber.padding(.top, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            controls
        }
        .padding(12)
        .background {
            GeometryReader { geo in
                PosterImage(url: nowPlaying.artworkURL)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .blur(radius: 28)
                    .opacity(0.45)
                    .clipped()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    private var fraction: Double {
        if let dragFraction { return dragFraction }
        guard nowPlaying.durationSeconds > 0 else { return 0 }
        return min(max(nowPlaying.positionSeconds / nowPlaying.durationSeconds, 0), 1)
    }

    private var scrubber: some View {
        VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule()
                        .fill(LinearGradient(colors: [SolfinDesign.solarOrange, SolfinDesign.solarGold],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, geo.size.width * fraction))
                }
                .frame(height: dragFraction == nil ? 4 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragFraction = min(max($0.location.x / geo.size.width, 0), 1) }
                    .onEnded { _ in
                        if let f = dragFraction { nowPlaying.seek(to: f * nowPlaying.durationSeconds) }
                        dragFraction = nil
                    })
            }
            .frame(height: 10)
            .animation(.easeOut(duration: 0.12), value: dragFraction == nil)
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(Self.clock(fraction * nowPlaying.durationSeconds)) of \(Self.clock(nowPlaying.durationSeconds))")
            .accessibilityAdjustableAction { direction in
                nowPlaying.skip(seconds: direction == .increment ? 10 : -10)
            }
            HStack {
                Text(Self.clock(fraction * nowPlaying.durationSeconds))
                Spacer()
                Text("−" + Self.clock(max(0, nowPlaying.durationSeconds * (1 - fraction))))
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(SolfinDesign.Control.textMuted)
        }
    }

    private var controls: some View {
        HStack(spacing: 18) {
            control("backward.end.fill", "Previous", enabled: nowPlaying.hasPreviousInQueue) { nowPlaying.playPrevious() }
            control("gobackward.10", "Back 10 seconds", enabled: nowPlaying.isSeekable) { nowPlaying.skip(seconds: -10) }
            Button { nowPlaying.togglePause() } label: {
                Image(systemName: nowPlaying.state == .paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(.white))
                    .shadow(color: SolfinDesign.solarOrange.opacity(0.35), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlaying.state == .paused ? "Play" : "Pause")
            control("goforward.10", "Forward 10 seconds", enabled: nowPlaying.isSeekable) { nowPlaying.skip(seconds: 10) }
            control("forward.end.fill", "Next", enabled: nowPlaying.hasNextInQueue) { nowPlaying.playNext() }
        }
        .frame(maxWidth: .infinity)
    }

    private func control(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        MenuBarIconButton(symbol: symbol, label: label, action: action)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Small borderless symbol button with a hover glow.
struct MenuBarIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(hovering ? SolfinDesign.solarGold : SolfinDesign.Control.text)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? SolfinDesign.Control.fillHover : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
