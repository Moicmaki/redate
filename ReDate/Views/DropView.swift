import SwiftUI
import AppKit

/// Fenêtre principale : zone de dépôt (contenu) et commandes en Liquid Glass.
struct DropView: View {
    @Environment(SessionViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTargeted = false
    @Namespace private var glassNamespace

    private var motion: ReDateMotion { ReDateMotion(reduceMotion: reduceMotion) }

    var body: some View {
        VStack(spacing: ReDateDesign.spacing) {
            dropZone
            footer
        }
        .padding(24)
        .frame(minWidth: 480, minHeight: 380)
        .background(Color.reDateBackground)
        .animation(motion.quick, value: isTargeted)
        .animation(motion.phase, value: model.phase)
        .sheet(isPresented: sheetPresented) {
            ConfigurationSheet()
                .environment(model)
                .interactiveDismissDisabled(model.phase == .processing)
        }
        .reDateAlert(model: model, isActive: model.phase == .idle || model.phase == .scanning)
    }

    private var dropZone: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image(systemName: isTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                .font(.system(size: 52, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
                .symbolEffect(.bounce, value: isTargeted)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Déposez vos fichiers ici")
                    .font(.title2.weight(.semibold))
                Text("Images, vidéos et autres fichiers")
                    .foregroundStyle(.secondary)
            }
            controls
                .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: ReDateDesign.zoneRadius, style: .continuous)
                .fill(isTargeted ? AnyShapeStyle(Color.accentColor.opacity(0.10)) : AnyShapeStyle(.fill.quinary))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReDateDesign.zoneRadius, style: .continuous)
                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: isTargeted ? 2 : 1.25, dash: isTargeted ? [] : [8, 6]))
        )
        .contentShape(RoundedRectangle(cornerRadius: ReDateDesign.zoneRadius, style: .continuous))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, model.canAddFiles else { return false }
            model.select(files)
            return true
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zone de dépôt des fichiers")
    }

    @ViewBuilder private var controls: some View {
        GlassGroup(spacing: 12) {
            if model.phase == .scanning {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Lecture des fichiers…")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .reDateGlassCapsule()
                .reDateGlassID("actions", in: glassNamespace)
                .reDateGlassTransition(matched: true, reduceMotion: reduceMotion)
            } else {
                VStack(spacing: 10) {
                    Button {
                        model.chooseFiles()
                    } label: {
                        Label("Choisir des fichiers…", systemImage: "plus")
                            .padding(.horizontal, 6)
                    }
                    .reDatePrimaryButton()
                    .controlSize(.large)
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(!model.canAddFiles)
                    .reDateGlassID("actions", in: glassNamespace)
                    .reDateGlassTransition(matched: true, reduceMotion: reduceMotion)

                    Button("Choisir un dossier…") { model.chooseFolder() }
                        .buttonStyle(.link)
                        .disabled(!model.canAddFiles)
                }
            }
        }
    }

    private var footer: some View {
        Label("Traitement local, sans connexion Internet.", systemImage: "lock.shield")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .symbolRenderingMode(.hierarchical)
            .accessibilityLabel("Traitement local, sans connexion Internet.")
    }

    private var sheetPresented: Binding<Bool> {
        Binding(
            get: { [.configuring, .processing, .results].contains(model.phase) },
            set: { presented in
                if !presented && (model.phase == .configuring || model.phase == .results) { model.finish() }
            }
        )
    }
}
