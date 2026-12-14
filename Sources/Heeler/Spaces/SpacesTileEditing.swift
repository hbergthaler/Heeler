import SwiftUI
import UIKit

/// The desktop's tile editor for a space, a task or a launcher entry: letters or an emoji, and a colour, saved
/// through `save`; a save that was not applied keeps the sheet open.
struct SpacesTileEditorSheet: View {
    let name: String
    let icon: HerdrAppShared.Icon?
    let automatic: HerdrAppTile
    let save: @MainActor (HerdrAppShared.Icon?) async -> HerdrAppSharedStore.SubmitOutcome

    @State private var typed: String
    @State private var color: String?
    @State private var isSaving = false
    @State private var notApplied: String?
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var swatchSide = 30.0

    init(
        name: String, icon: HerdrAppShared.Icon?, automatic: HerdrAppTile,
        save: @escaping @MainActor (HerdrAppShared.Icon?) async -> HerdrAppSharedStore.SubmitOutcome
    ) {
        self.name = name
        self.icon = icon
        self.automatic = automatic
        self.save = save
        _typed = State(initialValue: HerdrAppTile.text(icon?.text) ?? "")
        let stored = icon?.color?.lowercased() ?? ""
        _color = State(initialValue: stored.isEmpty ? nil : stored)
    }

    var body: some View {
        let preview = HerdrAppTile.edited(typed: typed, color: color, over: automatic)
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Tile(tile: preview)
                        Text(verbatim: name)
                        Spacer(minLength: 0)
                    }
                    LabeledContent("Letters") {
                        TextField("Automatic", text: $typed)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .onChange(of: typed) { _, text in
                                let cut = HerdrAppTile.text(text) ?? ""
                                if cut != text.trimmingCharacters(in: .whitespacesAndNewlines) { typed = cut }
                            }
                    }
                }
                if !preview.isEmoji {
                    Section("Color") {
                        Button {
                            color = nil
                        } label: {
                            HStack(spacing: 10) {
                                swatch(fill(automatic.fill), isPicked: color == nil)
                                Text("Automatic")
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(color == nil ? .isSelected : [])
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 10) {
                            ForEach(HerdrAppTile.swatches, id: \.self) { name in
                                Button {
                                    color = name
                                } label: {
                                    swatch(
                                        HerdrAppTile.color(name).flatMap { Color(hex: $0) } ?? .gray,
                                        isPicked: color == name)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Text(verbatim: name))
                                .accessibilityAddTraits(color == name ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section {
                    Button("Reset") { submit(nil) }
                        .disabled(icon == nil || isSaving)
                }
                if let notApplied {
                    Section {
                        Text(verbatim: notApplied)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(Text("Tile", comment: "Title of the sheet that edits a space's or task's tile: its letters and colour."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { submit(HerdrAppTile.icon(typed: typed, color: color, over: automatic)) }
                    }
                }
            }
        }
    }

    private func submit(_ icon: HerdrAppShared.Icon?) {
        isSaving = true
        Task {
            let outcome = await save(icon)
            isSaving = false
            if let message = outcome.notApplied {
                notApplied = message
            } else {
                dismiss()
            }
        }
    }

    private func swatch(_ fill: Color, isPicked: Bool) -> some View {
        RoundedRectangle(cornerRadius: swatchSide * 5 / 18)
            .fill(fill)
            .frame(width: swatchSide, height: swatchSide)
            .padding(3)
            .overlay {
                if isPicked {
                    RoundedRectangle(cornerRadius: (swatchSide + 6) * 5 / 18)
                        .strokeBorder(Color.primary, lineWidth: 2)
                }
            }
    }

    private func fill(_ fill: HerdrAppTile.Fill) -> Color {
        if case .color(let hex) = fill, let color = Color(hex: hex) { return color }
        return Color(uiColor: .systemGray)
    }
}
