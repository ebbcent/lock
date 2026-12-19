import SwiftUI

/// Aiguille vers l'écran courant et affiche erreurs, attente et messages.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            switch model.screen {
            case .welcome: WelcomeView()
            case .create: CreateVaultView()
            case .recoveryKey: RecoveryKeyView()
            case .unlock: UnlockView()
            case .main: MainView()
            }
        }
        .disabled(model.isBusy)
        .overlay {
            if model.isBusy {
                BusyOverlay(message: model.busyMessage)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(message: toast)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        #if DEBUG
        .modifier(DemoSettingsOpener())
        #endif
        .animation(.smooth(duration: 0.25), value: model.toast)
        .animation(.smooth(duration: 0.2), value: model.screen)
        .sheet(item: Binding(
            get: { model.backupToRestore.map(IdentifiedURL.init) },
            set: { if $0 == nil { model.backupToRestore = nil } }
        )) { identified in
            RestoreSheet(backupURL: identified.url)
                .environment(model)
        }
        .alert("Erreur", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

#if DEBUG
/// Mode démonstration : ouvre la fenêtre Réglages sur demande (depuis macOS 14,
/// seule l'action SwiftUI `openSettings` le permet en dehors du menu).
struct DemoSettingsOpener: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onChange(of: model.demoSettingsRequest) { openSettings() }
    }
}
#endif

/// URL utilisable comme élément de feuille (`sheet(item:)`).
struct IdentifiedURL: Identifiable {
    let url: URL
    var id: URL { url }
}

struct BusyOverlay: View {
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text(message).font(.callout).foregroundStyle(.secondary)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
    }
}

struct ToastView: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "checkmark.circle.fill")
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .frame(maxWidth: 560)
    }
}
