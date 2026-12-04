import SwiftUI

/// Visual language: a record deck. Albums are records, the run is a record playing, actions are glass.
enum Theme {
    static let accent = Color(red: 0.95, green: 0.42, blue: 0.33)    // needle-tip coral
    static let jp = Color(red: 0.93, green: 0.32, blue: 0.47)
    static let tw = Color(red: 0.25, green: 0.52, blue: 0.95)
    static let vinyl = Color(white: 0.07)
}

// MARK: - Liquid Glass with a pre-macOS 26 fallback

extension View {
    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// A glass panel; tinted glass when a color is given.
    @ViewBuilder func glassPanel(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint?.opacity(0.14)), in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            background((tint ?? .clear).opacity(0.12), in: RoundedRectangle(cornerRadius: cornerRadius))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder func glassCapsule(tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint?.opacity(0.55)), in: Capsule())
        } else {
            background((tint ?? .gray).opacity(0.75), in: Capsule())
        }
    }
}

// MARK: - Content cards (glass is for controls; scrolling content gets a light card)

extension View {
    func card(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        background((tint ?? .white).opacity(tint == nil ? 0.05 : 0.14), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(.white.opacity(0.08), lineWidth: 1))
    }

    /// Lets the artwork background run under the title bar; content fades softly beneath it.
    @ViewBuilder func transparentToolbar() -> some View {
        if #available(macOS 26.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar).scrollEdgeEffectStyle(.soft, for: .top)
        } else if #available(macOS 15.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self
        }
    }
}

// MARK: - Images

/// Artwork loader with an in-memory cache. Keeps showing the previous image until the next one
/// arrives, so the spinning record and scrolling rows never flash a placeholder.
@MainActor
final class ImageCache {
    static let shared = NSCache<NSURL, NSImage>()
}

struct CachedImage<Placeholder: View>: View {
    var url: URL?
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { placeholder() }
        }
        .task(id: url) {
            guard let url else { return }
            if let hit = ImageCache.shared.object(forKey: url as NSURL) { image = hit; return }
            guard let (data, _) = try? await URLSession.shared.data(from: url), let img = NSImage(data: data) else { return }
            ImageCache.shared.setObject(img, forKey: url as NSURL)
            image = img
        }
    }
}

// MARK: - Record

/// A vinyl record with the album artwork as its center label.
struct RecordDisc: View {
    var artwork: URL?
    var size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Theme.vinyl)
            // grooves
            ForEach(0..<Int(size / 9), id: \.self) { i in
                Circle()
                    .stroke(Color.white.opacity(i.isMultiple(of: 3) ? 0.07 : 0.035), lineWidth: 0.6)
                    .padding(size * 0.03 + CGFloat(i) * 4.2)
            }
            .mask(Circle().padding(size * 0.03))
            // light catching the grooves
            Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.16), .clear, .clear, .white.opacity(0.10), .clear],
                                          center: .center))
                .blendMode(.screen)
            // center label
            CachedImage(url: artwork) {
                LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.6)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: size * 0.36, height: size * 0.36)
            .clipShape(Circle())
            .overlay(Circle().stroke(.black.opacity(0.4), lineWidth: 1))
            Circle().fill(Color(white: 0.85)).frame(width: size * 0.025)  // spindle hole
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A turntable: plinth, platter, spinning record and a tonearm that drops onto the record while running.
struct Turntable: View {
    var artwork: URL?
    var playing: Bool
    var size: CGFloat = 300
    @State private var armDown = false

    var body: some View {
        let platter = size * 0.84
        ZStack(alignment: .topLeading) {
            // plinth
            RoundedRectangle(cornerRadius: size * 0.07)
                .fill(LinearGradient(colors: [Color(white: 0.20), Color(white: 0.11)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: size * 0.07).stroke(.white.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
            // platter + record
            ZStack {
                Circle().fill(Color(white: 0.16)).overlay(Circle().stroke(Color(white: 0.28), lineWidth: 2))
                TimelineView(.animation(paused: !playing)) { ctx in
                    RecordDisc(artwork: artwork, size: platter * 0.96)
                        // 33⅓ rpm = 200° per second
                        .rotationEffect(.degrees(playing ? ctx.date.timeIntervalSinceReferenceDate * 200 : 0))
                }
            }
            .frame(width: platter, height: platter)
            .offset(x: size * 0.05, y: (size * 1.0 - platter) / 2)
            // power light + speed
            HStack(spacing: 6) {
                Circle().fill(playing ? Color.green : Color(white: 0.3)).frame(width: 7, height: 7)
                    .shadow(color: playing ? .green : .clear, radius: 4)
                Text("33⅓").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.5))
            }
            .offset(x: size * 0.06, y: size * 0.92)
            Tonearm(length: size * 0.62)
                .rotationEffect(.degrees(armDown ? 24 : 0), anchor: UnitPoint(x: 0.5, y: 0.06))
                .offset(x: size * 0.86, y: size * 0.06)
        }
        .frame(width: size * 1.05, height: size)
        .onChange(of: playing, initial: true) { _, on in withAnimation(.spring(duration: 1.1, bounce: 0.15)) { armDown = on } }
    }
}

struct Tonearm: View {
    var length: CGFloat
    var body: some View {
        ZStack(alignment: .top) {
            Circle().fill(Color(white: 0.32)).frame(width: length * 0.16)  // pivot base
                .overlay(Circle().fill(Color(white: 0.55)).frame(width: length * 0.06))
            Capsule().fill(LinearGradient(colors: [Color(white: 0.78), Color(white: 0.55)], startPoint: .leading, endPoint: .trailing))
                .frame(width: length * 0.035, height: length * 0.9)
                .offset(y: length * 0.05)
            RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.25))  // headshell
                .frame(width: length * 0.08, height: length * 0.14)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.accent).frame(height: 3) }
                .offset(y: length * 0.9)
        }
        .frame(width: length * 0.16, height: length)
        .shadow(color: .black.opacity(0.4), radius: 4, x: 2, y: 3)
        .accessibilityHidden(true)
    }
}

/// The current artwork, blurred into the window background, like light off a record sleeve.
struct AmbientBackground: View {
    var artwork: URL?
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.10, blue: 0.14), Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
            CachedImage(url: artwork) { Color.clear }
                .blur(radius: 90)
                .opacity(0.55)
                .animation(.easeInOut(duration: 1.2), value: artwork)
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Album artwork as a sleeve with its record peeking out, for list rows.
struct Sleeve: View {
    var artwork: URL?
    var size: CGFloat
    var body: some View {
        ZStack(alignment: .leading) {
            RecordDisc(artwork: artwork, size: size * 0.92).offset(x: size * 0.38)
            CachedImage(url: artwork) {
                Image(systemName: "music.note").foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.35), radius: 4, x: 2, y: 2)
        }
        .frame(width: size * 1.4, height: size, alignment: .leading)
        .accessibilityHidden(true)
    }
}
