import SwiftUI
import AppKit

@main
struct ReDateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = SessionViewModel()

    var body: some Scene {
        Window("ReDate", id: "main") {
            MainWindowContent(appDelegate: appDelegate)
                .environment(model)
        }
        .defaultSize(width: 560, height: 440)
        .windowResizability(.contentMinSize)
        .commands { ReDateCommands(model: model, appDelegate: appDelegate) }
    }
}

private struct MainWindowContent: View {
    let appDelegate: AppDelegate
    @Environment(SessionViewModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var launched = false

    var body: some View {
        DropView()
            .onAppear {
                appDelegate.model = model
                appDelegate.openMainWindow = { openWindow(id: "main") }
                if !launched {
                    launched = true
                    model.onLaunch()
                }
            }
    }
}

struct ReDateCommands: Commands {
    let model: SessionViewModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Ouvrir…") {
                openWindow(id: "main")
                model.chooseFiles()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!model.canAddFiles)
            Button("Ouvrir un dossier…") {
                openWindow(id: "main")
                model.chooseFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!model.canAddFiles)
            Divider()
            Button("Fenêtre ReDate") { openWindow(id: "main") }
                .keyboardShortcut("0", modifiers: .command)
        }
        // AppKit refuse de quitter tant qu'une feuille est ouverte : ReDate ferme proprement la session
        // (ou demande confirmation pendant une écriture) puis quitte.
        CommandGroup(replacing: .appTermination) {
            Button("Quitter ReDate") { appDelegate.requestQuit() }
                .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .help) {}
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: SessionViewModel?
    var openMainWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openMainWindow?() }
        return true
    }

    private var sessionClosedForQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // « Quitter » depuis le Dock ou une autre app (événement Apple « quit ») suit le même chemin que ⌘Q.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleQuitEvent(_:withReplyEvent:)),
                                                     forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    }

    @objc private func handleQuitEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        MainActor.assumeIsolated { requestQuit() }
    }

    /// Quitter : pendant une écriture, confirmation puis arrêt propre ; sinon fermeture de la feuille
    /// (équivalent d'« Annuler » ou de « Terminé », sans aucune écriture) puis fin de l'application.
    @MainActor
    func requestQuit() {
        guard let model else { NSApp.terminate(nil); return }
        if model.phase == .processing {
            guard confirmStopForQuit() else { return }
            model.stopAndQuit { [weak self] in self?.closeSessionAndTerminate() }
        } else {
            closeSessionAndTerminate()
        }
    }

    @MainActor
    private func closeSessionAndTerminate() {
        sessionClosedForQuit = true
        guard let model, model.phase != .idle else { terminateNow(); return }
        model.finish()
        // Laisser la feuille se refermer avant de quitter (AppKit refuse de quitter avec une feuille attachée).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.terminateNow() }
    }

    @MainActor
    private func terminateNow() {
        NSApp.terminate(nil)
        sessionClosedForQuit = false   // atteint seulement si la fin a été refusée
    }

    @MainActor
    private func confirmStopForQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Un traitement est en cours"
        alert.informativeText = "ReDate va terminer ou annuler proprement le fichier en cours, puis quitter. Les fichiers déjà vérifiés restent modifiés ; les autres ne sont pas traités."
        alert.addButton(withTitle: "Arrêter et quitter")
        alert.addButton(withTitle: "Continuer")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Filet de sécurité (fermeture de session, autre chemin de sortie) : jamais d'abandon silencieux d'une écriture.
        guard !sessionClosedForQuit, let model, model.phase == .processing else { return .terminateNow }
        guard confirmStopForQuit() else { return .terminateCancel }
        model.stopAndQuit { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}
