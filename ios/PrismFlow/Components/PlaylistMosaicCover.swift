import SwiftUI

/// Renders a playlist cover honoring custom covers, built-in Favorites heart badge,
/// and 4-track 2x2 mosaic collage with 1:1 parity to Android PlaylistArt.
public struct PlaylistMosaicCover: View {
    public let playlistId: String
    public let customCoverUri: String?
    public let collageArtworkUris: [String?]
    public let fallbackArtworkUri: String?
    public let isFavorites: Bool
    public let cornerRadius: CGFloat
    public let revision: Int
    public let onlineAllowed: Bool

    public init(
        playlistId: String,
        customCoverUri: String? = nil,
        collageArtworkUris: [String?] = [],
        fallbackArtworkUri: String? = nil,
        isFavorites: Bool = false,
        cornerRadius: CGFloat = 18,
        revision: Int = 0,
        onlineAllowed: Bool = true
    ) {
        self.playlistId = playlistId
        self.customCoverUri = customCoverUri
        self.collageArtworkUris = collageArtworkUris
        self.fallbackArtworkUri = fallbackArtworkUri
        self.isFavorites = isFavorites
        self.cornerRadius = cornerRadius
        self.revision = revision
        self.onlineAllowed = onlineAllowed
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            if let custom = customCoverUri, !custom.isEmpty {
                ArtworkImageView(
                    uri: custom,
                    cornerRadius: cornerRadius,
                    variantSeed: playlistId,
                    revision: revision,
                    targetPixelSize: 384,
                    onlineAllowed: onlineAllowed
                )
            } else if !isFavorites && collageArtworkUris.count == 4 {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        mosaicCell(index: 0)
                        mosaicCell(index: 1)
                    }
                    HStack(spacing: 2) {
                        mosaicCell(index: 2)
                        mosaicCell(index: 3)
                    }
                }
                .background(Color.black.opacity(0.18))
                .clipShape(shape)
            } else {
                ZStack {
                    if let fallback = fallbackArtworkUri, !fallback.isEmpty, !isFavorites {
                        ArtworkImageView(
                            uri: fallback,
                            cornerRadius: cornerRadius,
                            variantSeed: playlistId,
                            revision: revision,
                            targetPixelSize: 384,
                            onlineAllowed: onlineAllowed
                        )
                    } else {
                        PrismGeneratedCoverView(
                            identity: playlistId,
                            subdued: isFavorites && (fallbackArtworkUri == nil)
                        )
                    }
                    if isFavorites {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(Color(prismHex: 0xF1F1FA))
                            .shadow(color: Color.black.opacity(0.28), radius: 8, x: 0, y: 4)
                    }
                }
                .clipShape(shape)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    @ViewBuilder
    private func mosaicCell(index: Int) -> some View {
        let uri = index < collageArtworkUris.count ? collageArtworkUris[index] : nil
        if let uri, !uri.isEmpty {
            ArtworkImageView(
                uri: uri,
                cornerRadius: 2,
                variantSeed: "\(playlistId):\(index)",
                revision: revision,
                targetPixelSize: 220,
                onlineAllowed: onlineAllowed
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            PrismGeneratedCoverView(identity: "\(playlistId):\(index)", subdued: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
