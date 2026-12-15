import SwiftUI
import AppKit

/// Direction artistique ReDate : Liquid Glass natif (macOS 26+) pour la couche de contrôles,
/// surfaces de contenu sobres, repli sur les matériaux et styles système (macOS 14–15).
enum ReDateDesign {
    static let zoneRadius: CGFloat = 28
    static let cardRadius: CGFloat = 16
    static let spacing: CGFloat = 16

    static var supportsLiquidGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// Crochet réservé aux captures de recette : simule « Réduire la transparence » sans toucher aux réglages du Mac.
    static let forceReduceTransparency = ProcessInfo.processInfo.environment["REDATE_UITEST_REDUCE_TRANSPARENCY"] == "1"
}

/// Fond de fenêtre : couleur système en clair, proche de #111111 en sombre (contenu, pas de verre).
extension Color {
    static let reDateBackground = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255, alpha: 1)
            : NSColor.windowBackgroundColor
    })
}

@available(macOS 26.0, *)
private func makeReDateGlass(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
}

extension View {
    /// Surface Liquid Glass (contrôle flottant) ; matériau natif avant macOS 26 ;
    /// surface opaque si « Réduire la transparence » est activé.
    func reDateGlass(cornerRadius: CGFloat = ReDateDesign.cardRadius, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(ReDateGlassModifier(shape: .rect(cornerRadius: cornerRadius), tint: tint, interactive: interactive))
    }

    /// Capsule Liquid Glass (pastilles d'état, barres d'actions).
    func reDateGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(ReDateGlassModifier(shape: .capsule, tint: tint, interactive: interactive))
    }

    /// Identité Liquid Glass pour les morphoses entre états (sans effet avant macOS 26).
    @ViewBuilder
    func reDateGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// Transition Liquid Glass à l'apparition/disparition : morphose (`matchedGeometry`) entre éléments
    /// partageant un `glassEffectID`, matérialisation sinon ; aucune animation si « Réduire les animations ».
    @ViewBuilder
    func reDateGlassTransition(matched: Bool, reduceMotion: Bool) -> some View {
        if #available(macOS 26.0, *) {
            glassEffectTransition(reduceMotion ? .identity : (matched ? .matchedGeometry : .materialize))
        } else {
            self
        }
    }

    /// Bouton principal : `.glassProminent` (macOS 26) ou `.borderedProminent`.
    @ViewBuilder
    func reDatePrimaryButton() -> some View {
        if #available(macOS 26.0, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }

    /// Bouton secondaire : `.glass` (macOS 26) ou `.bordered`.
    @ViewBuilder
    func reDateSecondaryButton() -> some View {
        if #available(macOS 26.0, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }

    /// Surface de contenu (liste, réglages) : remplissage sémantique, sans verre.
    func reDateContentCard(cornerRadius: CGFloat = ReDateDesign.cardRadius) -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.quinary, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}

/// Applique le verre natif, ou son repli, selon le système et les réglages d'accessibilité.
struct ReDateGlassModifier: ViewModifier {
    enum GlassShape { case rect(cornerRadius: CGFloat), capsule }
    let shape: GlassShape
    let tint: Color?
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        switch shape {
        case .rect(let radius): apply(content, RoundedRectangle(cornerRadius: radius, style: .continuous))
        case .capsule: apply(content, Capsule())
        }
    }

    @ViewBuilder
    private func apply<S: InsettableShape>(_ content: Content, _ shape: S) -> some View {
        if reduceTransparency || ReDateDesign.forceReduceTransparency {
            // Réduire la transparence : surface pleine et contrastée, sans flou ni réfraction.
            content
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .background((tint ?? .clear).opacity(0.18), in: shape)
                .overlay(shape.strokeBorder((tint ?? Color(nsColor: .separatorColor)).opacity(0.8)))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(makeReDateGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder((tint ?? Color(nsColor: .separatorColor)).opacity(0.45)))
        }
    }
}

/// Regroupe des éléments en verre pour qu'ils fusionnent et se morphosent ensemble.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Animation respectant « Réduire les animations ».
struct ReDateMotion {
    let reduceMotion: Bool
    var phase: Animation? { reduceMotion ? nil : .smooth(duration: 0.35) }
    var quick: Animation? { reduceMotion ? nil : .snappy(duration: 0.2) }
}

/// En-tête de section de la feuille.
struct SectionTitle: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .labelStyle(.titleAndIcon)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.primary)
    }
}

/// Pastille d'information (texte doublé par un symbole et une couleur).
struct StatusTag: View {
    let text: String
    let symbol: String
    var color: Color = .secondary

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.medium))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }
}
