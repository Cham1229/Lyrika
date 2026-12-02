import SwiftUI
import UIKit

struct WidgetThemePalette {
    let background: Color
    let accent: Color
    let foreground: Color
    let artworkOpacity: Double
    let artworkBlur: CGFloat

    init(theme: WidgetTheme) {
        switch theme {
        case .lightBg:
            background = Color(white: 0.98)
            accent = Color(white: 0.90)
            foreground = Color(white: 0.10)
            artworkOpacity = 0
            artworkBlur = 0
        case .darkBg:
            background = Color(white: 0.09)
            accent = Color(white: 0.17)
            foreground = .white
            artworkOpacity = 0
            artworkBlur = 0
        case .lightArtwork:
            background = Color(red: 0.97, green: 0.94, blue: 0.90)
            accent = Color(red: 0.86, green: 0.88, blue: 0.94)
            foreground = Color(white: 0.08)
            artworkOpacity = 0.20
            artworkBlur = 0
        case .darkArtwork:
            background = Color(red: 0.12, green: 0.13, blue: 0.18)
            accent = Color(red: 0.24, green: 0.16, blue: 0.24)
            foreground = .white
            artworkOpacity = 0.23
            artworkBlur = 0
        case .blurBg:
            background = Color(red: 0.11, green: 0.13, blue: 0.20)
            accent = Color(red: 0.27, green: 0.19, blue: 0.32)
            foreground = .white
            artworkOpacity = 0.30
            artworkBlur = 16
        }
    }
}

struct WidgetBackdrop: View {
    let palette: WidgetThemePalette
    let artwork: UIImage?

    var body: some View {
        GeometryReader { container in
            LinearGradient(colors: [palette.background, palette.accent], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    if palette.artworkOpacity > 0, let artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: container.size.width, height: container.size.height)
                            .blur(radius: palette.artworkBlur)
                            .opacity(palette.artworkOpacity)
                    }
                }
                .clipped()
        }
    }
}

struct WidgetArtwork: View {
    let image: UIImage?
    let style: WidgetArtworkStyle
    let available: CGFloat

    var body: some View {
        switch style {
        case .cover:
            let side = min(200, available)
            ArtworkImage(image: image, side: side)
                .clipShape(.rect(cornerRadius: min(12, side * 0.10)))
        case .vinyl:
            VinylArtwork(image: image, available: available)
        }
    }
}

private struct ArtworkImage: View {
    let image: UIImage?
    let side: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.48, green: 0.34, blue: 0.66), Color(red: 0.23, green: 0.19, blue: 0.41)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.36, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct VinylArtwork: View {
    let image: UIImage?
    let available: CGFloat
    private let grooveRadii: [CGFloat] = [0.9, 0.82, 0.74, 0.66, 0.58]

    var body: some View {
        // Scale the reference disc and tonearm together to fit compact WidgetKit families.
        let scale = min(1, available / 148)
        let disc = 132 * scale
        let armWidth = 21 * scale
        let armHeight = 86 * scale

        ZStack(alignment: .topTrailing) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.25), .black, Color(white: 0.18)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                ForEach(grooveRadii, id: \.self) { ring in
                    Circle()
                        .strokeBorder(.white.opacity(0.14), lineWidth: max(0.5, scale))
                        .frame(width: disc * ring, height: disc * ring)
                }
                ArtworkImage(image: image, side: disc * 0.45)
                    .clipShape(Circle())
                Circle()
                    .fill(.black)
                    .frame(width: 4 * scale, height: 4 * scale)
            }
            .frame(width: disc, height: disc)
            .frame(maxWidth: .infinity, alignment: .leading)

            Canvas { context, size in
                let pivot = CGPoint(x: size.width * 0.67, y: size.width * 0.33)
                let end = CGPoint(x: size.width * 0.25, y: size.height * 0.94)
                var arm = Path()
                arm.move(to: pivot)
                arm.addLine(to: CGPoint(x: pivot.x, y: size.height * 0.58))
                arm.addLine(to: end)
                context.stroke(arm, with: .color(Color(white: 0.70)), style: StrokeStyle(
                    lineWidth: 4 * scale, lineCap: .round, lineJoin: .round
                ))
                let pin = 11 * scale
                context.fill(Path(ellipseIn: CGRect(x: pivot.x - pin / 2, y: pivot.y - pin / 2,
                                                    width: pin, height: pin)), with: .color(Color(white: 0.47)))
                let head = 6 * scale
                context.fill(Path(roundedRect: CGRect(x: end.x - head / 2, y: end.y - head / 2,
                                                        width: head, height: head), cornerRadius: scale),
                             with: .color(Color(white: 0.82)))
            }
            .frame(width: armWidth, height: armHeight)
        }
        .frame(width: 148 * scale, height: disc)
        .accessibilityHidden(true)
    }
}
