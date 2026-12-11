import SwiftUI

// MARK: - Éditeur de recherche sauvegardée

struct SavedSearchEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let existing: SavedSearch?
    let onSave: (SavedSearch) -> Void

    @State private var name = ""
    @State private var nameContains = ""
    @State private var fileExtension = ""
    @State private var useDate = false
    @State private var modifiedAfter = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "Sauver la recherche" : "Modifier la recherche")
                .font(.app(size: 13, weight: .semibold))
            TextField("Nom de la recherche", text: $name)
            TextField("Nom contient…", text: $nameContains)
            TextField("Extension (ex. mkv)", text: $fileExtension)
            Toggle("Modifié depuis", isOn: $useDate)
            if useDate { DatePicker("Date", selection: $modifiedAfter, displayedComponents: .date) }
            HStack {
                Spacer()
                Button("Annuler") { dismiss() }
                Button("Enregistrer") {
                    let result = SavedSearch(id: existing?.id ?? UUID(),
                                             name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                             nameContains: nameContains,
                                             fileExtension: fileExtension,
                                             modifiedAfter: useDate ? modifiedAfter : nil)
                    guard !result.name.isEmpty else { return }
                    onSave(result)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            guard let existing else { return }
            name = existing.name
            nameContains = existing.nameContains
            fileExtension = existing.fileExtension
            if let date = existing.modifiedAfter {
                modifiedAfter = date
                useDate = true
            }
        }
    }
}
