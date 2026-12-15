import SwiftUI
import AppKit

/// Feuille unique : configuration, puis traitement et résultat dans la même feuille.
struct ConfigurationSheet: View {
    @Environment(SessionViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch model.phase {
            case .processing:
                ProcessingView().transition(.opacity)
            case .results:
                ResultView().transition(.opacity)
            default:
                ConfigurationForm().transition(.opacity)
            }
        }
        .animation(ReDateMotion(reduceMotion: reduceMotion).phase, value: model.phase)
        .frame(minWidth: 620, idealWidth: 640, minHeight: 580, idealHeight: 640)
        .reDateAlert(model: model)
    }
}

/// Alerte partagée par la fenêtre et la feuille (alerte système, Liquid Glass natif sous macOS 26).
struct ReDateAlertModifier: ViewModifier {
    let model: SessionViewModel
    var isActive = true

    func body(content: Content) -> some View {
        content.alert(model.alert?.title ?? "", isPresented: Binding(get: { isActive && model.alert != nil }, set: { if !$0 { model.alert = nil } }),
                      presenting: model.alert) { info in
            if let title = info.actionTitle {
                Button(title) { model.handleAlertAction(info.action) }
                Button("OK", role: .cancel) { model.dismissAlert(info) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { info in
            Text(info.message)
        }
    }
}

extension View {
    func reDateAlert(model: SessionViewModel, isActive: Bool = true) -> some View {
        modifier(ReDateAlertModifier(model: model, isActive: isActive))
    }
}

// MARK: - Configuration

struct ConfigurationForm: View {
    @Environment(SessionViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    FileListView()
                        .frame(height: 188)
                        .clipShape(RoundedRectangle(cornerRadius: ReDateDesign.cardRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: ReDateDesign.cardRadius, style: .continuous).strokeBorder(.separator.opacity(0.5)))
                    dateSelection.reDateContentCard()
                    embeddedSection.reDateContentCard()
                    previewSection.reDateContentCard()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .animation(ReDateMotion(reduceMotion: reduceMotion).quick, value: model.includeEmbedded)
                .animation(ReDateMotion(reduceMotion: reduceMotion).quick, value: model.keepBackup)
                .animation(ReDateMotion(reduceMotion: reduceMotion).quick, value: model.sameDate)
            }
            Divider()
            footer
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Modifier les dates").font(.title2.weight(.semibold))
                Text(countText).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button { model.chooseFiles() } label: { Label("Ajouter…", systemImage: "plus") }
                        .reDateSecondaryButton()
                        .help("Ajouter des fichiers à la liste")
                    Button(role: .destructive) { model.clearList() } label: { Label("Vider la liste", systemImage: "trash") }
                        .reDateSecondaryButton()
                        .disabled(model.entries.isEmpty && model.rejected.isEmpty)
                }
            }
        }
    }

    private var countText: String {
        let n = model.entries.count
        var text = n > 1 ? "\(n) fichiers retenus" : "\(n) fichier retenu"
        if model.duplicateCount > 0 { text += " · \(model.duplicateCount) doublon(s) ignoré(s)" }
        return text
    }

    private var dateSelection: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Dates à modifier", symbol: "calendar")
            HStack(spacing: 20) {
                Toggle("Date de création", isOn: $model.useCreation)
                Toggle("Date de modification", isOn: $model.useModification)
            }
            if model.useCreation && model.useModification {
                Toggle("Utiliser la même date", isOn: $model.sameDate)
            }
            if model.useCreation {
                DateTimeGroup(title: model.useModification && model.sameDate ? "Création et modification" : "Création",
                              input: $model.creationInput, timeZone: model.timeZone) { model.setNow(forModification: false) }
            }
            if model.showsModificationGroup {
                DateTimeGroup(title: "Modification", input: $model.modificationInput, timeZone: model.timeZone) {
                    model.setNow(forModification: true)
                }
            }
            if !model.useCreation && !model.useModification {
                Label("Cochez au moins une date à modifier.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.warnings, id: \.self) { warning in
                Label("Avertissement : \(warning)", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        }
    }

    private var embeddedSection: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Dates internes", symbol: "doc.text.magnifyingglass")
            Toggle("Harmoniser également les dates internes (EXIF, XMP, vidéo)", isOn: $model.includeEmbedded)
                .accessibilityIdentifier("optionDatesInternes")
                .disabled(model.engine == .checking || isEngineUnavailable)
            switch model.engine {
            case .unavailable(let message):
                Label("Option indisponible : \(message) Les dates Finder restent modifiables.", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red).font(.callout)
            case .checking:
                Label("Vérification du moteur interne…", systemImage: "hourglass").foregroundStyle(.secondary).font(.callout)
            default:
                EmptyView()
            }
            if model.includeEmbedded {
                embeddedDetails
                Divider().padding(.vertical, 2)
                Toggle("Conserver une copie des originaux", isOn: $model.keepBackup)
                    .accessibilityIdentifier("optionCopieOriginaux")
                if model.keepBackup {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Avant toute modification interne, une copie vérifiée de chaque original est enregistrée dans :")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Label(model.backupRoot.path, systemImage: "folder")
                                .font(.callout.monospaced())
                                .lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            Button("Modifier…") { model.chooseBackupFolder() }
                                .reDateSecondaryButton()
                                .controlSize(.small)
                        }
                    }
                } else {
                    Label("Sans copie conservée, le retour arrière ne sera pas possible pour les métadonnées internes après un enregistrement réussi.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("avertissementSansCopie")
                }
            }
        }
    }

    private var isEngineUnavailable: Bool {
        if case .unavailable = model.engine { return true }
        return false
    }

    private var embeddedDetails: some View {
        let preview = model.preview
        return VStack(alignment: .leading, spacing: 4) {
            Text("La date de prise de vue et la date de création du fichier ne sont pas forcément identiques : cette option les rapproche explicitement.")
                .font(.callout).foregroundStyle(.secondary)
            if !preview.compatibleFormats.isEmpty {
                Label("Formats compatibles : \(preview.compatibleFormats.sorted().joined(separator: ", ")) (\(preview.embedded) fichier(s))",
                      systemImage: "checkmark.seal")
                    .font(.callout)
            }
            if preview.finderOnly > 0 {
                Label("Finder uniquement : \(preview.finderOnly) fichier(s)", systemImage: "folder").font(.callout)
                ForEach(preview.finderOnlyReasons.sorted(by: { $0.key < $1.key }), id: \.key) { reason, count in
                    Text("• \(reason) (\(count))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !preview.ignoredFields.isEmpty {
                DisclosureGroup("Champs ignorés (\(preview.ignoredFields.count))") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(preview.ignoredFields.sorted(by: { $0.key < $1.key }), id: \.key) { field, count in
                            Text("• \(field) — \(count) fichier(s)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            }
        }
    }

    private var previewSection: some View {
        let preview = model.preview
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Aperçu", symbol: "eye")
            HStack(spacing: 8) {
                StatusTag(text: "\(preview.files) fichier(s)", symbol: "doc.on.doc", color: .accentColor)
                StatusTag(text: "\(preview.embedded) modification(s) interne(s)", symbol: "doc.badge.gearshape", color: .purple)
                StatusTag(text: "\(preview.finderOnly) Finder uniquement", symbol: "folder", color: .secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Aperçu : \(preview.files) fichiers, \(preview.embedded) modifications internes, \(preview.finderOnly) Finder uniquement")
            if let first = model.validEntries.first {
                exampleRow(first)
            }
            DisclosureGroup("Détails par fichier") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.validEntries) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.callout.weight(.medium))
                            Text(planDescription(entry)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
        }
    }

    private func exampleRow(_ entry: FileEntry) -> some View {
        let tz = model.timeZone
        return VStack(alignment: .leading, spacing: 3) {
            Text("Exemple : \(entry.name)").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if let c = model.effectiveCreation {
                beforeAfter("Création", DateMath.display(entry.finderDates.creation, in: tz), DateMath.display(c, in: tz))
            }
            if let m = model.effectiveModification {
                beforeAfter("Modification", DateMath.display(entry.finderDates.modification, in: tz), DateMath.display(m, in: tz))
            }
        }
    }

    private func beforeAfter(_ title: String, _ before: String, _ after: String) -> some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 86, alignment: .leading).foregroundStyle(.secondary)
            Text(before).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary).accessibilityLabel("devient")
            Text(after).fontWeight(.medium)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
    }

    private func planDescription(_ entry: FileEntry) -> String {
        guard model.includeEmbedded else { return "Dates Finder uniquement." }
        switch model.plan(for: entry) {
        case .write(let plan):
            let fields = plan.writes.map { $0.added ? "\($0.key) (ajouté)" : $0.key }.joined(separator: ", ")
            return "Finder + interne : \(fields)"
        case .notApplicable(let reason, _):
            return "Partiel — Finder uniquement : \(reason)"
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let blocker = model.saveBlocker {
                Label(blocker, systemImage: model.isReadingEmbedded ? "hourglass" : "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    Button("Annuler", role: .cancel) { model.finish() }
                        .reDateSecondaryButton()
                        .keyboardShortcut(.cancelAction)
                    Button("Enregistrer") { model.save() }
                        .reDatePrimaryButton()
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canSave)
                }
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

// MARK: - Sélecteur date/heure

struct DateTimeGroup: View {
    let title: String
    @Binding var input: DateInput
    let timeZone: TimeZone
    let onNow: () -> Void

    private static let range: ClosedRange<Date> = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: 1601, month: 1, day: 2))!...cal.date(from: DateComponents(year: 9999, month: 12, day: 30))!
    }()

    var body: some View {
        let resolution = input.resolution(in: timeZone)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(.callout.weight(.medium)).frame(minWidth: 96, alignment: .leading)
                DatePicker("Date (\(title))", selection: $input.day, in: Self.range, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .environment(\.timeZone, timeZone)
                    .environment(\.locale, Locale(identifier: "fr_FR"))
                TextField("HH:mm:ss", text: $input.time)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .font(.body.monospacedDigit())
                    .accessibilityLabel("Heure (\(title)), format heures deux-points minutes deux-points secondes")
                Button(action: onNow) { Label("Maintenant", systemImage: "clock.arrow.circlepath") }
                    .reDateSecondaryButton()
                    .controlSize(.small)
                    .help("Utiliser la date et l'heure actuelles (figées au clic)")
            }
            switch resolution {
            case .valid(let date):
                Label("Fuseau : \(DateMath.zoneDescription(timeZone, at: date))", systemImage: "globe")
                    .font(.caption).foregroundStyle(.secondary)
            case .ambiguous(let earlier, let later):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Heure ambiguë (passage à l'heure d'hiver) : choisissez le décalage.", systemImage: "questionmark.circle.fill")
                        .font(.caption).foregroundStyle(.orange)
                    Picker("Décalage", selection: $input.useLaterOffset) {
                        Text("UTC\(DateMath.offsetString(for: earlier, in: timeZone)) (première occurrence)").tag(false)
                        Text("UTC\(DateMath.offsetString(for: later, in: timeZone)) (seconde occurrence)").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    .font(.caption)
                }
            case .nonexistent:
                Label("Cette heure n'existe pas dans le fuseau \(timeZone.identifier) (passage à l'heure d'été). Choisissez une heure valide.",
                      systemImage: "xmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
            case .invalid:
                Label("Heure invalide : utilisez le format HH:mm:ss (ex. 14:05:30).", systemImage: "xmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }
}

// MARK: - Liste des fichiers

struct FileListView: View {
    @Environment(SessionViewModel.self) private var model

    var body: some View {
        List {
            ForEach(model.entries) { entry in
                FileRow(entry: entry, timeZone: model.timeZone) { model.remove(entry) }
            }
            if !model.rejected.isEmpty {
                Section("Éléments ignorés (\(model.rejected.count))") {
                    ForEach(model.rejected) { item in
                        HStack {
                            Image(systemName: "minus.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(item.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .background(.fill.quinary)
        .overlay {
            if model.entries.isEmpty && model.rejected.isEmpty {
                ContentUnavailableView("Liste vide", systemImage: "tray", description: Text("Ajoutez des fichiers."))
            }
        }
    }
}

struct FileRow: View {
    let entry: FileEntry
    let timeZone: TimeZone
    let onRemove: () -> Void

    var body: some View {
        DisclosureGroup {
            details
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                    .resizable().frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).lineLimit(1).truncationMode(.middle)
                    Text(entry.format.label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Créé \(DateMath.display(entry.finderDates.creation, in: timeZone))")
                    Text("Modifié \(DateMath.display(entry.finderDates.modification, in: timeZone))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                compatibility
                    .frame(width: 128, alignment: .leading)
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Retirer \(entry.name)")
                .help("Retirer de la liste")
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var compatibility: some View {
        if let issue = entry.issue {
            StatusTag(text: "Ignoré", symbol: "lock.fill", color: .red).help(issue)
                .accessibilityLabel("Ignoré : \(issue)")
        } else {
            switch entry.embedded {
            case .notApplicable:
                StatusTag(text: "Finder uniquement", symbol: "folder")
            case .pending:
                HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Lecture…").font(.caption) }
            case .read(let metadata):
                if metadata.provenanceDetected {
                    StatusTag(text: "Provenance signée", symbol: "checkmark.shield", color: .orange)
                } else if metadata.dateTags.isEmpty {
                    StatusTag(text: entry.format.createsMissingEXIF ? "EXIF à créer" : "Aucune date interne",
                              symbol: entry.format.createsMissingEXIF ? "plus.circle" : "minus.circle")
                } else {
                    StatusTag(text: families(metadata), symbol: "doc.badge.gearshape", color: .accentColor)
                }
            case .failed:
                StatusTag(text: "Lecture impossible", symbol: "exclamationmark.triangle", color: .orange)
            case .engineUnavailable:
                StatusTag(text: "Moteur indisponible", symbol: "exclamationmark.triangle", color: .orange)
            }
        }
    }

    private func families(_ metadata: EmbeddedMetadata) -> String {
        var set: [String] = []
        for spec in TagCatalog.specs where !spec.existingKeys(in: metadata.tags).isEmpty && !set.contains(spec.family.rawValue) {
            set.append(spec.family.rawValue)
        }
        return set.joined(separator: ", ")
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let issue = entry.issue { Text(issue).font(.caption).foregroundStyle(.red) }
            switch entry.embedded {
            case .read(let metadata):
                if let type = metadata.fileType { Text("Type réel : \(type)").font(.caption) }
                if metadata.dateTags.isEmpty {
                    Text("Aucune date interne lue.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(metadata.dateTags, id: \.key) { tag in
                    Text("\(tag.key) : \(tag.value)").font(.caption.monospaced()).textSelection(.enabled)
                }
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.orange)
            case .notApplicable:
                Text(entry.format.finderOnlyReason).font(.caption).foregroundStyle(.secondary)
            case .pending:
                Text("Lecture en cours…").font(.caption)
            case .engineUnavailable:
                Text("Moteur interne indisponible : dates internes non lues.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 32)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Traitement

struct ProcessingView: View {
    @Environment(SessionViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 48, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.pulse, options: .repeating, isActive: !model.stopRequested)
                .accessibilityHidden(true)
            Text("Traitement de \(model.progress.index) sur \(model.progress.total)")
                .font(.title3.weight(.semibold))
                .contentTransition(.numericText())
            ProgressView(value: Double(max(model.progress.index - 1, 0)), total: Double(max(model.progress.total, 1)))
                .progressViewStyle(.linear)
                .frame(maxWidth: 420)
                .accessibilityLabel("Progression")
                .accessibilityValue("\(model.progress.index) sur \(model.progress.total)")
            GlassGroup(spacing: 8) {
                if !model.progress.name.isEmpty {
                    Text(model.progress.name)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .reDateGlassCapsule()
                        .reDateGlassTransition(matched: false, reduceMotion: reduceMotion)
                }
            }
            .frame(minHeight: 30)
            if model.stopRequested {
                Label("Arrêt demandé : fin propre du fichier en cours…", systemImage: "hand.raised.fill")
                    .foregroundStyle(.orange)
            }
            Spacer()
            HStack {
                Spacer()
                Button(role: .destructive) { model.requestStop() } label: { Label("Arrêter", systemImage: "stop.fill") }
                    .reDateSecondaryButton()
                    .controlSize(.large)
                    .disabled(model.stopRequested)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }
}
