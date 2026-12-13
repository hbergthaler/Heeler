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
                        Text(host.displayName).tag(Host.ID?.some(host.id))
                    }
                }
                .accessibilityIdentifier("settings.herdrAppHome")
            } footer: {
                Text(
                    "Heeler mirrors the Herdr desktop app's tasks, pinned spaces and tiles from this Host. Automatic uses the Host whose desktop app answered."
                )
            }
            if let home = store.homeHostID, !store.machineList.isEmpty {
                Section {
                    ForEach(candidates.filter { $0.id != home }) { host in
                        Picker(host.displayName, selection: machineSelection(store, host: host.id)) {
                            Text(automaticMachineTitle(store, host: host.id)).tag(String?.none)
                            ForEach(store.machineList, id: \.name) { machine in
                                Text(verbatim: machine.name).tag(String?.some(machine.coreID))
                            }
                        }
                        .accessibilityIdentifier("settings.herdrAppMachine")
                    }
                } header: {
                    Text("Desktop Machines")
                } footer: {
                    Text(
                        "Heeler matches each Host to the machine the Herdr desktop app calls it, by its herdr-core or its name. Choose a machine when a match is missing or wrong."
                    )
                }
            }
        }
    }

    /// The Host's choice, a machine's core id, while the home's list has that machine.
    /// Choosing a machine takes it from any other Host that chose it.
    private func machineSelection(_ store: HerdrAppSharedStore, host: Host.ID) -> Binding<String?> {
        Binding(
            get: {
                guard let coreID = store.machineOverrides[host],
                    store.machineList.contains(where: { $0.coreID == coreID })
                else { return nil }
                return coreID
            },
            set: { store.setMachineOverride($0, for: host) })
    }

    private func automaticMachineTitle(_ store: HerdrAppSharedStore, host: Host.ID) -> String {
        guard let name = store.automaticMachine(of: host) else { return String(localized: "Automatic") }
        return String(
            localized: "Automatic (\(name))",
            comment: "Settings picker choice that follows the automatic match; the argument is the matched Host's or machine's name.")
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
        return String(
            localized: "Automatic (\(detected.displayName))",
            comment: "Settings picker choice that follows the automatic match; the argument is the matched Host's or machine's name.")
    }
}
