import SwiftUI

/// The desktop's tile editor for a space, a task or a launcher entry: letters or an emoji, and a colour, saved
/// through `save`; a save that was not applied keeps the sheet open.
struct SpacesTileEditorSheet: View {
    let name: String
    let icon: HerdrAppShared.Icon?
    let automatic: HerdrAppTile
    let save: @MainActor (HerdrAppShared.Icon?) async -> HerdrAppSharedStore.SubmitOutcome

    @State private var typed: String
    @State private var color: String?
    /// The tile the sheet opened on, or the one shown when Save last reported a conflict.
    @State private var opened: HerdrAppShared.Icon?
    /// Whether the desktop refused the last Save as a conflict; the next Save then starts from the tile shown.
    @State private var refused = false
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
        _opened = State(initialValue: icon)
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
                                swatch(automatic.fill.color, isPicked: color == nil)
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
            .disabled(isSaving)
            .navigationTitle(Text("Tile", comment: "Title of the sheet that edits a space's or task's tile: its letters and colour."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { submit(HerdrAppTile.icon(typed: typed, color: color, over: automatic)) }
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func submit(_ edited: HerdrAppShared.Icon?) {
        // A refresh may have read a desktop change of this tile since the sheet opened, and the desktop accepts
        // any change on the revision read last. Save reports that change as a conflict without sending; after a
        // conflict the tile shown is the one opened on, so the next Save overwrites on purpose.
        if icon != opened, !refused {
            opened = icon
            notApplied = HerdrAppSharedStore.SubmitOutcome.conflict.notApplied
            return
        }
        opened = icon
        refused = false
        isSaving = true
        Task {
            let outcome = await save(edited)
            isSaving = false
            refused = outcome == .conflict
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
}
