import SwiftUI

extension ConsoleView {
    var spacesModel: SpacesTabModel {
        SpacesTabModel(
            workspaces: console.workspacesByHost, agents: console.agents, terminals: console.terminals,
            namedSpaces: console.hostNamedSpaces, spaceFolders: console.hostSpaceFolders,
            shared: herdrAppShared?.shared ?? HerdrAppShared(values: [:]),
            machines: herdrAppShared?.machines
                ?? HerdrAppMachines(home: nil, machines: [], hosts: [], overrides: [:]),
            readyHosts: Set(console.hostStatuses.filter { $0.value == .connected }.keys)
                .subtracting(console.hostsAwaitingSnapshot))
    }

    func openSpacePane(_ terminal: ConsoleTerminal) {
        selectedTab.wrappedValue = terminal.isAgent ? .agents : .terminals
        selectTerminal(terminal)
        detailDidOpenFromSidebar()
    }

    @ViewBuilder
    func spacesTab() -> some View {
        let model = spacesModel
        Group {
            if usesSidebarNavigation {
                NavigationSplitView {
                    SpacesListView(
                        model: model, selection: $spaceSelection, refresh: refreshSpaces, open: openSpacePane)
                        .environment(\.isSidebarColumn, true)
                        .modifier(SidebarListChrome(
                            shown: .spaces, lists: shownSidebarLists,
                            isPresented: $isShowingSpacesListMenu, titleFrame: $spacesListMenuTitleFrame,
                            select: { selectedTab.wrappedValue = $0 }, footer: tabSidebarFooter))
                } detail: {
                    NavigationStack {
                        Group {
                            if let spaceSelection {
                                SpacesDestinationView(destination: spaceSelection, model: model, open: openSpacePane)
                            } else {
                                SpacesEmptyDetail()
                            }
                        }
                        .navigationDestination(for: SpacesDestination.self) { destination in
                            SpacesDestinationView(destination: destination, model: model, open: openSpacePane)
                        }
                    }
                    .id(spaceSelection)
                    .readableColumn()
                }
                .background {
                    ConsoleTabBarBridge(chromeScheme: nil, hidesBar: true, request: tabBarRequest)
                }
                .toolbarVisibility(.hidden, for: .tabBar)
            } else {
                SpacesTabView(model: model, refresh: refreshSpaces, open: openSpacePane)
            }
        }
        .task { await herdrAppShared?.refreshWhileShown() }
    }

    private func refreshSpaces() async {
        await herdrAppShared?.refresh()
    }
}
