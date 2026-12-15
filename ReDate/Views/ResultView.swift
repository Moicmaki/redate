import SwiftUI

/// Résultat du lot, dans la même feuille.
struct ResultView: View {
    @Environment(SessionViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = Set<UUID>()
    @Namespace private var glassNamespace

    private let order: [ProcessingStatus] = [.failed, .partial, .success, .unchanged, .skipped, .cancelled]

    var body: some View {
        let summary = model.summary
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(summary.headline).font(.title2.weight(.semibold))
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        pill(.success, count: summary.count(.success), color: .green)
                        pill(.partial, count: summary.count(.partial), color: .orange)
                        pill(.failed, count: summary.count(.failed), color: .red)
                    }
                }
                if !summary.secondary.isEmpty {
                    Text(summary.secondary).foregroundStyle(.secondary)
                }
            }

            List(selection: $selection) {
                ForEach(order, id: \.self) { status in
                    let items = model.results.filter { $0.status == status }
                    if !items.isEmpty {
                        Section("\(status.label) (\(items.count))") {
                            ForEach(items) { ResultRow(result: $0, timeZone: model.timeZone).tag($0.id) }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(.fill.quinary)
            .clipShape(RoundedRectangle(cornerRadius: ReDateDesign.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: ReDateDesign.cardRadius, style: .continuous).strokeBorder(.separator.opacity(0.5)))

            GlassGroup(spacing: 8) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Button { model.reveal(selection) } label: { Label("Afficher dans le Finder", systemImage: "folder") }
                            .help("Afficher la sélection (ou tous les fichiers) dans le Finder")
                        if !model.backupURLs.isEmpty || model.backupSession != nil {
                            Button { model.revealBackups() } label: { Label("Afficher les sauvegardes", systemImage: "externaldrive") }
                        }
                        Button { model.copySummary() } label: { Label("Copier le résumé", systemImage: "doc.on.doc") }
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        if !model.restorableResults.isEmpty {
                            Button { model.restoreDates() } label: {
                                Label("Restaurer les dates (\(model.restorableResults.count))", systemImage: "arrow.uturn.backward")
                            }
                            .help("Rétablit les dates Finder d'origine des opérations Finder seules, si les fichiers n'ont pas changé")
                        }
                        if !model.retryableResults.isEmpty {
                            Button { model.retryFinderOnly() } label: {
                                Label("Relancer en Finder seul (\(model.retryableResults.count))", systemImage: "arrow.clockwise")
                            }
                            .help("Modifier uniquement les dates Finder des fichiers dont l'écriture interne a échoué")
                        }
                        Spacer()
                        Button("Terminé") { model.finish() }
                            .reDatePrimaryButton()
                            .controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .reDateSecondaryButton()
            }
        }
        .padding(20)
        .animation(ReDateMotion(reduceMotion: reduceMotion).quick, value: model.results)
    }

    private func pill(_ status: ProcessingStatus, count: Int, color: Color) -> some View {
        Label(status.counted(count), systemImage: status.symbol)
            .font(.callout.weight(.semibold))
            .foregroundStyle(count > 0 ? color : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .reDateGlassCapsule(tint: count > 0 ? color.opacity(0.25) : nil)
            .reDateGlassID(status.rawValue, in: glassNamespace)
    }
}

struct ResultRow: View {
    let result: ProcessingResult
    let timeZone: TimeZone

    private var color: Color {
        switch result.status {
        case .success: return .green
        case .partial, .cancelled: return .orange
        case .failed: return .red
        case .unchanged, .skipped: return .secondary
        }
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 3) {
                if let before = result.finderBefore {
                    Text("Avant — création \(DateMath.display(before.creation, in: timeZone)), modification \(DateMath.display(before.modification, in: timeZone))")
                }
                if let after = result.finderAfter {
                    Text("Après (relu) — création \(DateMath.display(after.creation, in: timeZone)), modification \(DateMath.display(after.modification, in: timeZone))")
                }
                ForEach(result.embeddedTags, id: \.key) { tag in
                    Text("\(tag.key) : \(tag.before ?? "absent") → \(tag.after)\(tag.added ? " (ajouté)" : "")")
                }
                ForEach(result.ignoredFields, id: \.self) { Text("Ignoré — \($0)") }
                if let backup = result.backupURL { Text("Sauvegarde : \(backup.path)").textSelection(.enabled) }
                if let rescue = result.rescueURL { Text("Copie de secours : \(rescue.path)").textSelection(.enabled).foregroundStyle(.red) }
                Text(result.url.path).textSelection(.enabled).foregroundStyle(.tertiary)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.leading, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: result.status.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(color)
                    .font(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(result.name).lineLimit(1).truncationMode(.middle)
                        StatusTag(text: result.restored ? "Restauré" : result.status.label,
                                  symbol: result.restored ? "arrow.uturn.backward" : result.status.symbol, color: color)
                    }
                    Text(result.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
