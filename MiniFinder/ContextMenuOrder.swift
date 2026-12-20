import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

enum ContextMenuAction: String, CaseIterable, Identifiable {
    case copy, paste, delete, openWith, undo, redo, newFolder, copyPath, cut, rename, batchRename
    case deleteImmediately, renameMedia, analyzeDisk, compareFolder, compress, colorPick, toggleHidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .copy: return "Copier"
        case .paste: return "Coller"
        case .delete: return "Supprimer"
        case .openWith: return "Ouvrir avec"
        case .undo: return "Annuler"
        case .redo: return "Rétablir"
        case .newFolder: return "Nouveau dossier"
        case .copyPath: return "Copier le chemin"
        case .cut: return "Couper"
        case .rename: return "Renommer"
        case .batchRename: return "Renommer en lot…"
        case .deleteImmediately: return "Supprimer immédiatement…"
        case .renameMedia: return "Renommer automatiquement…"
        case .analyzeDisk: return "Analyser l'espace disque…"
        case .compareFolder: return "Comparer avec un dossier…"
        case .compress: return "Compresser…"
        case .colorPick: return "Couleur de fond…"
        case .toggleHidden: return "Afficher les fichiers cachés"
        }
    }

    var selector: Selector {
        let name = rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        return NSSelectorFromString("menu" + name + ":")
    }

    init?(selector: Selector?) {
        guard let selector, let action = Self.allCases.first(where: { $0.selector == selector }) else { return nil }
        self = action
    }

    fileprivate var group: Int {
        switch self {
        case .copy, .paste, .delete, .openWith: return 0
        case .undo, .redo: return 1
        case .newFolder: return 2
        case .copyPath, .cut: return 3
        case .rename, .batchRename, .deleteImmediately: return 4
        case .renameMedia, .analyzeDisk, .compareFolder, .compress: return 5
        case .colorPick: return 6
        case .toggleHidden: return 7
        }
    }
}

final class ContextMenuOrder: ObservableObject {
    static let storageKey = "contextMenu.actionOrder"
    @Published private(set) var actions: [ContextMenuAction] = ContextMenuAction.allCases
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: Self.storageKey) ?? []
        var seen = Set<ContextMenuAction>()
        let known = saved.compactMap(ContextMenuAction.init(rawValue:)).filter { seen.insert($0).inserted }
        actions = known + ContextMenuAction.allCases.filter { !seen.contains($0) }
    }

    func move(_ action: ContextMenuAction, onto target: ContextMenuAction) {
        guard let from = actions.firstIndex(of: action),
              let to = actions.firstIndex(of: target), from != to else { return }
        actions.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        save()
    }

    func move(_ action: ContextMenuAction, by offset: Int) {
        guard let from = actions.firstIndex(of: action),
              offset == -1 || offset == 1,
              actions.indices.contains(from + offset) else { return }
        actions.swapAt(from, from + offset)
        save()
    }

    func reset() {
        actions = ContextMenuAction.allCases
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func save() {
        defaults.set(actions.map(\.rawValue), forKey: Self.storageKey)
    }

    /// Déplace les mêmes objets AppKit : leurs cibles, états et titres restent intacts.
    func apply(to menu: NSMenu) {
        let items = menu.items.filter { !$0.isSeparatorItem }
        let organizer = items.first { $0.action == NSSelectorFromString("menuOrganize:") }
        var commands: [ContextMenuAction: NSMenuItem] = [:]
        for item in items {
            if let action = ContextMenuAction(selector: item.action) { commands[action] = item }
        }
        let others = items.filter { ContextMenuAction(selector: $0.action) == nil && $0 !== organizer }
        menu.removeAllItems()
        var previousGroup: Int?
        for action in actions {
            guard let item = commands[action] else { continue }
            if let previousGroup, previousGroup != action.group { menu.addItem(.separator()) }
            menu.addItem(item)
            previousGroup = action.group
        }
        for item in others { menu.addItem(item) }
        if let organizer {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(organizer)
        }
    }
}

// MARK: - Organisation du menu

struct ContextMenuOrderEditor: View {
    @ObservedObject var order: ContextMenuOrder
    var onDone: () -> Void
    @State private var selected: ContextMenuAction? = .copy
    @State private var dragging: ContextMenuAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ordre des commandes").font(.app(size: 13, weight: .semibold))
            Text("Glissez les commandes ou utilisez les flèches.")
                .font(.app(size: 12))
                .foregroundStyle(.secondary)
            List(selection: $selected) {
                ForEach(order.actions) { action in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                        Text(action.title)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .tag(action)
                    .onDrag {
                        selected = action
                        dragging = action
                        return NSItemProvider(object: action.rawValue as NSString)
                    }
                    .onDrop(of: [.plainText], delegate: ContextMenuOrderDropDelegate(
                        target: action, order: order, dragging: $dragging))
                }
            }
            .listStyle(.inset)
            HStack {
                Button { moveSelected(by: -1) } label: { Label("Monter", systemImage: "arrow.up") }
                    .disabled(!canMove(by: -1))
                Button { moveSelected(by: 1) } label: { Label("Descendre", systemImage: "arrow.down") }
                    .disabled(!canMove(by: 1))
                Spacer()
                Button("Réinitialiser") { order.reset() }
            }
            HStack {
                Spacer()
                Button("Terminé", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 440, height: 560)
        .onExitCommand(perform: onDone)
    }

    private func canMove(by offset: Int) -> Bool {
        guard let selected, let index = order.actions.firstIndex(of: selected) else { return false }
        return order.actions.indices.contains(index + offset)
    }

    private func moveSelected(by offset: Int) {
        guard let selected else { return }
        order.move(selected, by: offset)
    }
}

private struct ContextMenuOrderDropDelegate: DropDelegate {
    let target: ContextMenuAction
    let order: ContextMenuOrder
    @Binding var dragging: ContextMenuAction?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        order.move(dragging, onto: target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dragging == nil ? nil : DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard dragging != nil else { return false }
        dragging = nil
        return true
    }
}
