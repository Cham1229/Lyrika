import CoreImage
import SwiftUI
import UIKit

struct PlaybackPalette {
    let accent: Color
    let backdrop: Color

    static let fallback = Self(hue: 0.47, saturation: 0.28)

    private init(hue: Double, saturation: Double) {
        accent = Color(hue: hue, saturation: min(saturation, 0.30), brightness: 0.98)
        backdrop = Color(hue: hue, saturation: max(saturation, 0.46), brightness: 0.23)
    }

    @MainActor private static let context = CIContext(options: [.cacheIntermediates: false])

    @MainActor
    static func from(_ artwork: UIImage) -> Self {
        guard let input = artwork.ciImage ?? artwork.cgImage.map({ CIImage(cgImage: $0) }),
              !input.extent.isEmpty, !input.extent.isInfinite else { return .fallback }
        let color = input.applyingFilter("CIAreaAverage", parameters: ["inputExtent": CIVector(cgRect: input.extent)])
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return }
            context.render(color, toBitmap: address, rowBytes: 4, bounds: bounds, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        guard pixel[3] >= 128 else { return .fallback }

        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        let average = UIColor(
            red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255, alpha: 1
        )
        guard average.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil),
              saturation >= 0.08 else { return .fallback }
        return Self(hue: Double(hue), saturation: Double(saturation))
    }
}

@MainActor
struct PlaybackArtworkReader<Content: View>: View {
    let url: URL?
    let localImage: UIImage?
    @ViewBuilder let content: (UIImage?, PlaybackPalette) -> Content

    @State private var loaded: LoadedArtwork?

    private struct ArtworkIdentity: Equatable {
        let url: URL?
        let localImage: ObjectIdentifier?
    }

    private struct LoadedArtwork {
        let identity: ArtworkIdentity
        let image: UIImage
        let palette: PlaybackPalette
    }

    var body: some View {
        let identity = ArtworkIdentity(url: url, localImage: localImage.map { ObjectIdentifier($0) })
        let current = loaded?.identity == identity ? loaded : nil

        content(current?.image ?? localImage, current?.palette ?? .fallback)
            .task(id: identity) {
                loaded = nil
                if let localImage {
                    loaded = LoadedArtwork(identity: identity, image: localImage, palette: .from(localImage))
                } else if let url, let (data, response) = try? await URLSession.shared.data(from: url),
                          !Task.isCancelled, let response = response as? HTTPURLResponse,
                          (200..<300).contains(response.statusCode), let image = UIImage(data: data) {
                    loaded = LoadedArtwork(identity: identity, image: image, palette: .from(image))
                }
            }
    }
}

struct PlaybackArtwork: View {
    let image: UIImage?
    var size: CGFloat = 46

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.primary.opacity(0.09))
                    .overlay {
                        Image(systemName: "waveform")
                            .font(.system(size: size * 0.38, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityHidden(true)
    }
}
