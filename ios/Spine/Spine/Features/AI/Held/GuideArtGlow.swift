import SwiftUI

/// The light behind the suggestions' carousel: the art of the poster in front, blurred and saturated in the image cache, at
/// the top of the screen and fading to black, which is Home's own glow behind an open tile (`HomeGlow`'s image layers, its
/// cross-fade and its gradient). It is as tall as Home's open glow, takes the top of the room it is given, and carries on
/// from poster to poster as the carousel is swiped. With no `media` it fades out, still showing the last picture while it
/// goes.
///
/// The stage draws it behind everything, over the black page, whenever the carousel is up (`GuideFrontKey`), with the
/// poster that `GuideGlowKey` says in front; at other times the stage's own light is the title's plain colour.
struct GuideArtGlow: View {
    let media: MediaSummary?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var layers = GlowLayers<GlowArt>()

    private var art: GlowArt? {
        HomeArtworkAtmosphereModel.url(for: media).map(GlowArt.init)
    }

    var body: some View {
        Color.clear
            .frame(height: HomeDesign.Metric.glowHeight)
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    ForEach(layers.aliveLayers, id: \.token) { layer in
                        GlowImageLayer(
                            art: layer.art,
                            fades: layers.upper != nil && layer.token == layers.upperToken
                        ) { finished in
                            layers.fadeCompleted(of: finished)
                        }
                    }
                }
                // Only the pictures fade: SwiftUI fades each layer by itself, and a thinned black over them leaves a hard line.
                .opacity(media == nil ? 0 : 1)
                .animation(HomeDesign.Motion.glowCrossfade(reduceMotion: reduceMotion), value: media == nil)
            }
            // A plain overlay, not a mask: the page behind is black and the bottom stop is solid black.
            .overlay {
                LinearGradient(
                    stops: GlowSpec.gradientStops.map {
                        Gradient.Stop(color: .black.opacity($0.opacity), location: $0.location)
                    },
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: art, initial: true) { old, art in
                // With nothing to show it keeps its last picture, so it does not go out before it has faded.
                guard let art else { return }
                if old == nil || old == art {
                    // Lit from dark, or drawn for the first time: the whole light fades in, so its picture is simply there under
                    // it, and what it showed the last time it was lit is not.
                    layers = GlowLayers()
                    layers.show(art)
                    layers.fadeCompleted(of: art)
                } else {
                    layers.show(art)
                }
            }
    }
}
