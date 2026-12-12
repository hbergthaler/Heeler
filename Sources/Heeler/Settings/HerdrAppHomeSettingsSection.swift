import SwiftUI

/// Settings' choice of the Herdr App Home, shown while any herdr-core Host is in the catalog.
struct HerdrAppHomeSettingsSection: View {
    @Environment(HerdrAppSharedStore.self) private var store: HerdrAppSharedStore?

    var body: some View {
        if let store, !store.candidates.isEmpty {
            let candidates = store.candidates
            Section {
                Picker("Herdr App Home", selection: selection(store, candidates: candidates)) {
                    Text(automaticTitle(store, candidates: candidates)).tag(Host.ID?.none)
                    ForEach(candidates) { host in
                        Text(host.hostName).tag(Host.ID?.some(host.id))
                    }
                }
                .accessibilityIdentifier("settings.herdrAppHome")
            } footer: {
                Text(
                    "Heeler mirrors the Herdr desktop app's tasks, pinned spaces and tiles from this Host. Automatic uses the Host whose desktop app answered."
                )
            }
        }
    }

    private func selection(_ store: HerdrAppSharedStore, candidates: [Host]) -> Binding<Host.ID?> {
        Binding(
            get: {
                guard let id = store.overrideHostID, candidates.contains(where: { $0.id == id }) else { return nil }
                return id
            },
            set: { store.overrideHostID = $0 })
    }

    private func automaticTitle(_ store: HerdrAppSharedStore, candidates: [Host]) -> String {
        guard let detected = candidates.first(where: { $0.id == store.detectedHostID }) else {
            return String(localized: "Automatic")
        }
        return String(localized: "Automatic (\(detected.hostName))")
    }
}
