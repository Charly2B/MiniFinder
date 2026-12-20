import SwiftUI
import UniformTypeIdentifiers

/// Ordre manuel des partages d'un NAS : noms connus dans l'ordre mémorisé,
/// nouveaux partages à la suite dans leur ordre d'arrivée.
enum ShareOrder {
    static func arranged(_ names: [String], savedOrder: [String]) -> [String] {
        let present = Set(names)
        var seen = Set<String>()
        let known = savedOrder.filter { present.contains($0) && seen.insert($0).inserted }
        return known + names.filter { !seen.contains($0) }
    }

    /// Place `dragged` à l'emplacement de `target`.
    static func moved(_ names: [String], dragged: String, onto target: String) -> [String] {
        guard let from = names.firstIndex(of: dragged),
              let to = names.firstIndex(of: target), from != to else { return names }
        var result = names
        result.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
        return result
    }
}

/// Classement en direct : la ligne glissée prend la place de celle survolée.
private struct ShareDropDelegate: DropDelegate {
    let target: String
    @Binding var dragged: String?
    let move: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != target else { return }
        move(dragged, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}

struct ShareListView: View {
    @EnvironmentObject var theme: ThemeStore
    @ObservedObject private var ejector = SidebarVolumeEjector.shared
    let hostDisplayName: String
    let host: String
    @Binding var nasRootURL: URL?

    @StateObject private var session: NASSession
    @State private var isVisible = false
    @State private var shareOrder: [String] = []
    @State private var draggedShare: String?

    private var shareOrderKey: String { "nasShares.order." + NASHostIdentity.normalizedHost(host) }

    init(hostDisplayName: String, host: String, nasRootURL: Binding<URL?>) {
        self.hostDisplayName = hostDisplayName
        self.host            = host
        self._nasRootURL     = nasRootURL
        self._session        = StateObject(wrappedValue: NASSession(nasName: hostDisplayName, host: host))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let message = session.credentialSaveError {
                Text(message)
                    .font(.app(size: 12))
                    .foregroundStyle(theme.mainText.opacity(0.7))
                    .padding(10)
            }
            Divider()
            content.disabled(ejector.isEjecting)
        }
        .onAppear {
            isVisible = true
            nasRootURL = nil
            shareOrder = UserDefaults.standard.stringArray(forKey: shareOrderKey) ?? []
            session.load()
        }
        .onDisappear {
            isVisible = false
            password = ""
            session.invalidate()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch session.state {

        case .idle, .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Connexion…").foregroundStyle(theme.mainText.opacity(0.7)).font(.app(size: 12))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ThemeSurfaceBackground(theme: theme, key: .col0)
            }

        case .needsLogin(let error):
            loginForm(error: error)

        case .ready(let shares):
            if shares.isEmpty {
                Text("Aucun partage disponible")
                    .foregroundStyle(theme.mainText.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        ThemeSurfaceBackground(theme: theme, key: .col0)
                    }
            } else {
                let ordered = arranged(shares)
                // Bandes alternées comme les colonnes (`RowStripes`), sans les traits de séparation.
                let stripe = Color(nsColor: RowStripes.color(forBackgroundHex: theme.hexValue(for: .col0)))
                List {
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, share in
                        let selected = share.mountURL.map { $0.path == nasRootURL?.path } ?? false
                        HStack {
                            // Pastille : verte = monté, rond vide = non monté.
                            Circle()
                                .fill(share.isMounted ? Color.green : .clear)
                                .overlay {
                                    if !share.isMounted {
                                        Circle().strokeBorder(.white, lineWidth: 1.5)
                                    }
                                }
                                .frame(width: 9, height: 9)
                            Text(share.name).foregroundStyle(.white)
                            Spacer()
                            if !share.isMounted {
                                Image(systemName: "chevron.right")
                                    .font(.app(size: 10))
                                    .foregroundStyle(.white)
                            }
                        }
                        .opacity(share.isMounted ? 1 : 0.5)
                        .contentShape(Rectangle())
                        // Pas de Button : il capterait le glissement de la ligne.
                        .onTapGesture { tap(share) }
                        // onDrag/onDrop : `.onMove` de List ne se déclenche pas ici.
                        .onDrag {
                            draggedShare = share.name
                            return NSItemProvider(object: share.name as NSString)
                        }
                        .onDrop(of: [.text], delegate: ShareDropDelegate(
                            target: share.name,
                            dragged: $draggedShare,
                            move: { dragged, target in
                                let names = ShareOrder.moved(ordered.map(\.name), dragged: dragged, onto: target)
                                withAnimation(.easeInOut(duration: 0.15)) { shareOrder = names }
                                UserDefaults.standard.set(names, forKey: shareOrderKey)
                            }))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .sidebarSelectionHighlight(selected, role: .share)
                        .listRowBackground(index.isMultiple(of: 2) ? stripe : Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background {
                    ThemeSurfaceBackground(theme: theme, key: .col0)
                }
            }

        case .error(let msg):
            VStack(spacing: 12) {
                Image(systemName: "network.slash").font(.app(size: 32)).foregroundStyle(.orange)
                Text(msg).font(.app(size: 12)).foregroundStyle(theme.mainText).multilineTextAlignment(.center)
                Button("Réessayer") { session.retry() }.buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ThemeSurfaceBackground(theme: theme, key: .col0)
            }
        }
    }

    // MARK: - Login form

    @State private var user:     String = ""
    @State private var password: String = ""
    @State private var remember: Bool   = true

    private func loginForm(error: String?) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield").font(.app(size: 36)).foregroundStyle(.blue)
            Text(hostDisplayName).font(.app(size: 13, weight: .semibold)).foregroundStyle(theme.mainText)

            if let err = error {
                Text(err).font(.app(size: 10)).foregroundStyle(.red).multilineTextAlignment(.center)
            }

            VStack(spacing: 8) {
                TextField("Nom d'utilisateur", text: $user)
                    .textFieldStyle(.roundedBorder)
                SecureField("Mot de passe", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { login() }
                Toggle("Mémoriser", isOn: $remember)
                    .font(.app(size: 10))
                    .foregroundStyle(theme.mainText)
            }
            .frame(width: 200)

            Button("Se connecter", action: login)
                .buttonStyle(.borderedProminent)
                .disabled(user.isEmpty || password.isEmpty)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ThemeSurfaceBackground(theme: theme, key: .col0)
        }
    }

    private func login() {
        nasRootURL = nil
        session.loginAndLoad(user: user, password: password, save: remember)
    }

    // MARK: - Ordre manuel

    private func arranged(_ shares: [NASSession.MountedShare]) -> [NASSession.MountedShare] {
        let byName = Dictionary(shares.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return ShareOrder.arranged(shares.map(\.name), savedOrder: shareOrder).compactMap { byName[$0] }
    }

    // MARK: - Tap share

    private func tap(_ share: NASSession.MountedShare) {
        nasRootURL = nil
        session.mountShare(share) { url in
            guard isVisible else { return }
            if let url { nasRootURL = url }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Image(systemName: "display").foregroundStyle(theme.mainText)
            Text(hostDisplayName).foregroundStyle(theme.mainText).lineLimit(1)
            Spacer()
            Text("SMB").font(.app(size: 10)).foregroundStyle(theme.mainText.opacity(0.4))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(theme.mainText.opacity(0.1)))
            Button { nasRootURL = nil; session.retry() } label: {
                Image(systemName: "arrow.clockwise").foregroundStyle(theme.mainText.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help("Actualiser")
            if case .ready = session.state {
                Button {
                    nasRootURL = nil
                    password = ""
                    user = ""
                    session.logout()
                } label: {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(theme.mainText.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Se déconnecter")
            }
        }
        .padding(10)
        .background {
            ThemeSurfaceBackground(theme: theme, key: .nasHeaderBg)
        }
    }
}
