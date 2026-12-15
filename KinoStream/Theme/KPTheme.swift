import SwiftUI

enum KPTheme {
    static let background = Color(red: 0.04, green: 0.04, blue: 0.04)      // #0A0A0A
    static let surface = Color(red: 0.10, green: 0.10, blue: 0.11)         // #1A1A1C
    static let surfaceElevated = Color(red: 0.15, green: 0.15, blue: 0.17) // #26262B
    static let accentOrange = Color(red: 1.0, green: 0.33, blue: 0.0)      // #FF5500
    static let accentOrangeLight = Color(red: 1.0, green: 0.48, blue: 0.0) // #FF7A00
    static let ratingGreen = Color(red: 0.23, green: 0.70, blue: 0.23)     // #3BB33B
    static let ratingGray = Color(red: 0.47, green: 0.47, blue: 0.47)
    static let textSecondary = Color(white: 0.62)

    static let orangeGradient = LinearGradient(
        colors: [accentOrange, accentOrangeLight],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let goldRatingGradient = LinearGradient(
        colors: [
            Color(red: 0.87, green: 0.68, blue: 0.25),
            Color(red: 0.70, green: 0.50, blue: 0.14)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct KPRatingBadge: View {
    let rating: Double
    var isLarge: Bool = false

    var body: some View {
        Text(String(format: "%.1f", rating))
            .font(.system(size: isLarge ? 14 : 11, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, isLarge ? 8 : 6)
            .padding(.vertical, isLarge ? 4 : 2.5)
            .background(badgeBackground)
            .clipShape(RoundedRectangle(cornerRadius: isLarge ? 6 : 4, style: .continuous))
    }

    @ViewBuilder
    private var badgeBackground: some View {
        if rating >= 8.2 {
            KPTheme.goldRatingGradient
        } else if rating >= 7.0 {
            KPTheme.ratingGreen
        } else {
            KPTheme.ratingGray
        }
    }
}

struct KPPosterImage: View {
    let url: URL?
    var cornerRadius: CGFloat = 10

    @State private var loadedImage: UIImage?

    private var displayImage: UIImage? {
        if let loadedImage { return loadedImage }
        if let url { return PosterCache.shared.memoryImage(for: url) }
        return nil
    }

    var body: some View {
        // Color.clear задаёт ровный размер по внешнему .frame, а overlay с scaledToFill
        // обрезается по этим границам и не вылезает на соседние подписи/таймкод.
        Color.clear
            .overlay {
                if let uiImage = displayImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        KPTheme.surface
                        Image(systemName: "film")
                            .font(.title3)
                            .foregroundStyle(KPTheme.textSecondary.opacity(0.4))
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: url) {
                guard let url else {
                    loadedImage = nil
                    return
                }
                if let cached = PosterCache.shared.memoryImage(for: url) {
                    loadedImage = cached
                    return
                }
                loadedImage = nil
                let img = await PosterCache.shared.loadImage(for: url)
                if !Task.isCancelled {
                    loadedImage = img
                }
            }
    }
}

extension View {
    /// Стеклянная поверхность в стиле Liquid Glass (iOS 26/27) с запасным
    /// однотонным вариантом для более старых версий iOS.
    @ViewBuilder
    func kpGlass<S: InsettableShape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Фон строки списка в стеклянном стиле.
struct KPGlassRowBackground: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
        }
    }
}