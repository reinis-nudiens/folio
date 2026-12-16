import FolioCore
import SwiftUI

@MainActor
struct GoogleConflictDialog: View {
    @ObservedObject var workspace: Workspace
    @State private var choices: [GoogleCellLocation: GoogleConflictChoice] = [:]

    var body: some View {
        let conflicts = workspace.googleConflicts
        VStack(alignment: .leading, spacing: 13) {
            Text("Review sync conflicts").font(.system(size: 21, weight: .semibold))
            Text("These cells changed in Folio and Google Sheets. Choose which value to keep for each cell.")
                .foregroundStyle(FolioPalette.muted)
            HStack {
                Button("Use Google for all") { choices = Dictionary(uniqueKeysWithValues: conflicts.map { ($0.id, .useGoogle) }) }
                Button("Keep Folio for all") {
                    choices = Dictionary(uniqueKeysWithValues: conflicts.map { ($0.id, .keepFolio(expectedGoogleValue: $0.googleValue)) })
                }
                Spacer()
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(conflicts) { conflict in
                        Text("\(conflict.sheetName) · \(conflict.location.address.name)")
                            .font(.system(size: 12, weight: .semibold))
                        HStack(spacing: 8) {
                            choice("Folio", value: conflict.folioValue, id: conflict.id, decision: .keepFolio(expectedGoogleValue: conflict.googleValue))
                            choice("Google Sheets", value: conflict.googleValue, id: conflict.id, decision: .useGoogle)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { workspace.dismissGoogleConflicts() }.keyboardShortcut(.cancelAction)
                Button("Apply and sync") { workspace.resolveGoogleConflicts(choices) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(conflicts.isEmpty || conflicts.contains { choices[$0.id] == nil })
            }
        }
        .padding(22)
        .frame(width: 600, height: 403)
        .background(FolioPalette.canvas)
    }

    private func choice(_ label: String, value: CellInput?, id: GoogleCellLocation, decision: GoogleConflictChoice) -> some View {
        let selected = choices[id] == decision
        return Button {
            choices[id] = decision
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FolioPalette.muted)
                Text(value?.editorText ?? "Empty cell")
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(2)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? FolioPalette.selection : Color.white, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? FolioPalette.accent : FolioPalette.line) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
