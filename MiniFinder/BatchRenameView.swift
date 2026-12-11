import SwiftUI
import AppKit

// MARK: - Renommage en lot générique

/// Renommage en lot pour TOUS types d'éléments (inspiré de FileOctopus) :
/// modes Remplacer / Préfixe-Suffixe / Séquence numérotée / Casse, avec
/// aperçu AVANT → APRÈS recalculé en direct et conflits marqués ✕.
/// L'application est UNE opération ⌘Z (une seule UndoOperation).
/// Le renommage média TMDB (`MediaRenameView`) n'est pas touché.
struct BatchRenameView: View {
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    let files: [URL]
    let undoStack: UndoStore
    let onDone: () -> Void

    // MARK: Modèle de mode

    enum Mode: String, CaseIterable, Identifiable {
        case replace      // substituerSearch → replace
        case prefixSuffix // ajouter un préfixe et/ou un suffixe
        case sequence     // numérotation avec joker ### dans un motif
        case caseChange   // minuscule / MAJUSCULE / Capitalisé

        var id: String { rawValue }
        var label: String {
            switch self {
            case .replace:      return "Remplacer un texte"
            case .prefixSuffix: return "Ajouter préfixe / suffixe"
            case .sequence:     return "Séquence numérotée"
            case .caseChange:   return "Minuscule / Majuscule"
            }
        }
    }

    enum CaseStyle: String, CaseIterable, Identifiable {
        case lower, upper, capitalized
        var id: String { rawValue }
        var label: String {
            switch self {
            case .lower:       return "minuscule"
            case .upper:       return "MAJUSCULE"
            case .capitalized: return "Capitalisé"
            }
        }
    }

    // MARK: État

    @State private var mode: Mode = .replace
    @State private var searchString: String = ""
    @State private var replaceString: String = ""
    @State private var ignoreCase: Bool = false
    @State private var prefixString: String = ""
    @State private var suffixString: String = ""
    @State private var sequencePattern: String = ""    // « Vacances ### »
    @State private var sequenceStart: Int = 1
    @State private var caseStyle: CaseStyle = .lower
    @State private var isApplying: Bool = false

    // MARK: Calcul des nouveaux noms (extension systématiquement préservée)

    private struct Proposal {
        let url: URL
        let newName: String          // "" si la règle ne modifie rien
        var status: String           // raison du blocage ("" = OK)
    }

    /// Joker de numérotation : chaque `#` = un chiffre, complété par des zéros.
    private static let sequenceToken = "#"

    private func proposedName(for url: URL, sequenceIndex: Int) -> String {
        let original = url.lastPathComponent
        let ext  = url.pathExtension
        let stem = ext.isEmpty ? original : String(original.dropLast(ext.count + 1))

        func rebuild(_ newStem: String) -> String {
            ext.isEmpty ? newStem : "\(newStem).\(ext)"
        }

        switch mode {
        case .replace:
            guard !searchString.isEmpty else { return "" }
            let stem2: String
            if ignoreCase {
                // Substitution insensible à la casse (première occurrence de chaque match).
                guard let re = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: searchString),
                                                        options: [.caseInsensitive]) else { return "" }
                let full = NSRange(stem.startIndex..., in: stem)
                stem2 = re.stringByReplacingMatches(in: stem, options: [], range: full,
                                                    withTemplate: replaceString.replacingOccurrences(of: "\\", with: "\\\\"))
            } else {
                stem2 = stem.replacingOccurrences(of: searchString, with: replaceString)
            }
            return stem2 == stem ? "" : rebuild(stem2)

        case .prefixSuffix:
            guard !prefixString.isEmpty || !suffixString.isEmpty else { return "" }
            let stem2 = prefixString + stem + suffixString
            return stem2 == stem ? "" : rebuild(stem2)

        case .sequence:
            let digits = max(sequencePattern.filter { $0 == Self.sequenceToken.first }.count, 1)
            let number = String(sequenceIndex, radix: 10)
            let padded  = String(repeating: "0", count: max(0, digits - number.count)) + number
            let stem2: String
            if sequencePattern.isEmpty {
                stem2 = "\(stem) \(padded)"
            } else if sequencePattern.contains(Self.sequenceToken) {
                stem2 = sequencePattern.replacingOccurrences(of: Self.sequenceToken, with: padded)
            } else {
                // Pas de joker : le numéro est ajouté à la fin du motif.
                stem2 = "\(sequencePattern) \(padded)"
            }
            return stem2 == stem ? "" : rebuild(stem2)

        case .caseChange:
            let stem2: String
            switch caseStyle {
            case .lower:       stem2 = stem.lowercased()
            case .upper:       stem2 = stem.uppercased()
            case .capitalized: stem2 = stem.lowercased()
                    .split(separator: " ")
                    .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    .joined(separator: " ")
            }
            return stem2 == stem ? "" : rebuild(stem2)
        }
    }

    /// Aperçu : recalculé à chaque frappe (aucun état conservé).
    private var proposals: [Proposal] {
        // Index de séquence : ordinateur d'apparition dans la sélection.
        var seq = sequenceStart
        return files.map { url in
            let newName = proposedName(for: url, sequenceIndex: seq)
            seq += 1
            var status = ""
            if !newName.isEmpty {
                if newName.contains("/") { status = "Interdit dans un nom de fichier" }
            }
            return Proposal(url: url, newName: newName, status: status)
        }
    }

    // MARK: Compteurs

    private var validCount: Int {
        proposals.filter { !$0.newName.isEmpty && $0.status.isEmpty }.count
    }
    private var hasConflict: Bool {
        let changed = proposals.filter { !$0.newName.isEmpty && $0.status.isEmpty }
        var names = Set<String>()
        for proposal in changed {
            if !names.insert(proposal.newName.lowercased()).inserted { return true }
            let target = proposal.url.deletingLastPathComponent().appendingPathComponent(proposal.newName)
            let belongsToSelection = files.contains { $0.path.caseInsensitiveCompare(target.path) == .orderedSame }
            if FileManager.default.fileExists(atPath: target.path) && !belongsToSelection {
                return true
            }
        }
        return false
    }

    // MARK: Vue

    var body: some View {
        VStack(spacing: 0) {
            // ── En-tête ──
            HStack {
                Text("Renommer en lot — \(files.count) élément\(files.count > 1 ? "s" : "")")
                    .font(.app(size: 13, weight: .semibold))
                Spacer()
                if isApplying { ProgressView().controlSize(.small) }
            }
            .padding(14)
            Divider()

            // ── Champs du mode choisi ──
            VStack(alignment: .leading, spacing: 10) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch mode {
                case .replace:
                    HStack(spacing: 8) {
                        Text("Chercher")
                            .foregroundStyle(theme.mainText.opacity(0.6))
                        TextField("texte à remplacer", text: $searchString)
                        Text("Par")
                            .foregroundStyle(theme.mainText.opacity(0.6))
                        TextField("remplacement", text: $replaceString)
                    }
                    Toggle("Insensible à la casse", isOn: $ignoreCase)
                        .font(.app(size: 12))
                case .prefixSuffix:
                    HStack(spacing: 8) {
                        Text("Préfixe")
                            .foregroundStyle(theme.mainText.opacity(0.6))
                        TextField("début du nom", text: $prefixString)
                        Text("Suffixe")
                            .foregroundStyle(theme.mainText.opacity(0.6))
                        TextField("fin du nom", text: $suffixString)
                    }
                case .sequence:
                    HStack(spacing: 8) {
                        Text("Motif")
                            .foregroundStyle(theme.mainText.opacity(0.6))
                        TextField("Vacances ###", text: $sequencePattern)
                        Text("Départ")
                            .foregroundStyle(theme.mainText.opacity(0.6))
                        Stepper("\(sequenceStart)", value: $sequenceStart, in: 0...99999)
                            .fixedSize()
                    }
                    Text("Chaque « # » donne un chiffre : ### → 001, 002… (extrémité du nom, extension préservée)")
                        .font(.app(size: 11))
                        .foregroundStyle(theme.mainText.opacity(0.45))
                case .caseChange:
                    Picker("Casse", selection: $caseStyle) {
                        ForEach(CaseStyle.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .frame(width: 620)
            .padding(.vertical, 12)

            Divider()

            // ── Aperçu AVANT → APRÈS ──
            ScrollView {
                LazyVStack(spacing: 0) {
                    if mode == .replace {
                        headerRow("CHERCHER « \(searchString) » → « \(replaceString) »")
                    }
                    ForEach(displayed, id: \.url) { p in
                        previewRow(p)
                        Divider()
                    }
                    if files.count > displayed.count {
                        Text("… et \(files.count - displayed.count) autres")
                            .font(.app(size: 11))
                            .foregroundStyle(theme.mainText.opacity(0.4))
                            .padding(.vertical, 8)
                    }
                }
            }

            Divider()
            HStack {
                Text("\(validCount) à renommer" + (hasConflict ? " — conflits ✕ à corriger" : ""))
                    .font(.app(size: 10))
                    .foregroundStyle(hasConflict ? .orange : .secondary)
                Spacer()
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Appliquer aux \(validCount)") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApplying || validCount == 0 || hasConflict)
            }
            .padding(14)
        }
        .frame(width: 700, height: 520)
    }

    private var displayed: [Proposal] {
        // Fusion statuts de conflit dans l'aperçu (jusqu'à 300 lignes pour rester fluide).
        var result: [Proposal] = []
        var seen: [String: String] = [:]
        for p in proposals {
            var status = p.status
            if status.isEmpty, !p.newName.isEmpty {
                let key = p.newName.lowercased()
                if let firstWhoTookIt = seen[key] {
                    if firstWhoTookIt != p.url.lastPathComponent {
                        status = "Doublon ✕ « \(firstWhoTookIt) »"
                    }
                } else {
                    let target = p.url.deletingLastPathComponent().appendingPathComponent(p.newName)
                    let belongsToSelection = files.contains {
                        $0.path.caseInsensitiveCompare(target.path) == .orderedSame
                    }
                    if FileManager.default.fileExists(atPath: target.path), !belongsToSelection {
                    status = "Nom déjà pris ✕"
                    }
                }
                seen[key] = p.url.lastPathComponent
            }
            result.append(Proposal(url: p.url, newName: p.newName, status: status))
            if result.count >= 300 { break }
        }
        return result
    }

    private func headerRow(_ title: String) -> some View {
        Text(title)
            .font(.app(size: 11, weight: .semibold))
            .foregroundStyle(theme.mainText.opacity(0.4))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
    }

    private func previewRow(_ p: Proposal) -> some View {
        HStack(spacing: 10) {
            Image(systemName: p.url.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(theme.mainText.opacity(0.4))
            Text(p.url.lastPathComponent)
                .font(.app(size: 12))
                .foregroundStyle(theme.mainText.opacity(p.status.isEmpty ? 0.55 : 0.35))
                .lineLimit(1)
            if !p.newName.isEmpty && p.status.isEmpty {
                Image(systemName: "arrow.right")
                    .font(.app(size: 10))
                    .foregroundStyle(theme.mainText.opacity(0.35))
                Text(p.newName)
                    .font(.app(size: 13, weight: .medium))
                    .foregroundStyle(theme.mainText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !p.status.isEmpty {
                Text("✕ \(p.status)")
                    .font(.app(size: 12))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: Application

    /// Renomme hors thread principal, avec passes successives pour les chaînes
    /// de conflits (A→B tant que B n'a pas été renommé en C), puis enregistre
    /// TOUT ensemble : une seule opération ⌘Z dans `undoStack`.
    private func apply() {
        let targets = proposals.filter { !$0.newName.isEmpty && $0.status.isEmpty }
        guard !targets.isEmpty else { return }
        isApplying = true

        DispatchQueue.global(qos: .userInitiated).async {
            var remaining = targets
            var done: [PathPair] = []
            var failures: [(name: String, error: String)] = []

            var passesLeft = 3
            while !remaining.isEmpty && passesLeft >= 0 {
                var stillPending: [URL: String] = [:]
                for p in remaining {
                    let dest = p.url.deletingLastPathComponent().appendingPathComponent(p.newName)
                    if FileManager.default.fileExists(atPath: dest.path) {
                        if passesLeft == 0 {
                            failures.append((p.url.lastPathComponent, "Un fichier « \(p.newName) » existe déjà"))
                        } else {
                            stillPending[p.url] = p.newName   // retenté à la passe suivante
                        }
                        continue
                    }
                    do {
                        try FileManager.default.moveItem(at: p.url, to: dest)
                        done.append(PathPair(source: p.url, destination: dest))
                    } catch {
                        failures.append((p.url.lastPathComponent, error.localizedDescription))
                    }
                }
                remaining = stillPending.map { Proposal(url: $0.key, newName: $0.value, status: "") }
                passesLeft -= 1
            }

            DispatchQueue.main.async {
                self.isApplying = false
                if !done.isEmpty {
                    self.undoStack.record(
                        label: "Renommage en lot",
                        operation: UndoOperation(kind: .rename, items: done))
                }
                if !failures.isEmpty {
                    let alert = NSAlert()
                    alert.messageText     = "Certains renommages ont échoué"
                    alert.informativeText = failures
                        .prefix(20)
                        .map { "\($0.name) : \($0.error)" }
                        .joined(separator: "\n")
                    alert.alertStyle      = .warning
                    alert.runModal()
                }
                self.onDone()
                self.dismiss()
            }
        }
    }
}

// MARK: - Notification

extension Notification.Name {
    static let batchRenameRequested = Notification.Name("MiniFinder.batchRenameRequested")
}
