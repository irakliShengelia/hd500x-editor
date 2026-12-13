import HD500XKit
import SwiftUI

/// Picks a slot for "Save to Another Slot…".
struct SaveToSlotSheet: View {
    @Environment(PedalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var set = 0
    @State private var preset = 0

    private var destination: PresetLocation? { PresetLocation(set: set, preset: preset) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save “\(store.live?.name ?? "")” to another slot")
                .font(.headline)
            Picker("Setlist", selection: $set) {
                ForEach(0..<PresetLocation.setCount, id: \.self) { s in
                    Text("\(s + 1) · \(store.setlistTitle(s))").tag(s)
                }
            }
            Picker("Slot", selection: $preset) {
                ForEach(0..<PresetLocation.presetsPerSet, id: \.self) { p in
                    Text(slotLabel(p)).tag(p)
                }
            }
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let destination { store.save(to: destination) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(destination == nil || !store.canEdit)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            set = store.location?.set ?? 0
            preset = store.location?.preset ?? 0
            store.loadSetlist(set)
        }
        .onChange(of: set) { store.loadSetlist(set) }
    }

    private func slotLabel(_ p: Int) -> String {
        guard let location = PresetLocation(set: set, preset: p) else { return "" }
        return "\(location.bankName) · \(store.stored[location]?.name ?? "…")"
    }

    private var note: String {
        let replaced = destination.flatMap { store.stored[$0]?.name }.map { "Replaces “\($0)”. " } ?? ""
        return replaced + "The version it replaces is kept in Documents › HD500X Editor › Replaced."
    }
}
