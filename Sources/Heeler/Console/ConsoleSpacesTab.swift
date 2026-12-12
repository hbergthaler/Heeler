import SwiftUI

extension ConsoleView {
    var spacesModel: SpacesTabModel {
        SpacesTabModel(
            workspaces: console.workspacesByHost, agents: console.agents, terminals: console.terminals,
            namedSpaces: console.hostNamedSpaces, shared: herdrAppShared?.shared ?? HerdrAppShared(values: [:]),
            machines: herdrAppShared?.machines
                ?? HerdrAppMachines(home: nil, machines: [], hosts: [], overrides: [:]))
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
                    SpacesListView(model: model, selection: $spaceSelection, refresh: refreshSpaces)
                        .environment(\.isSidebarColumn, true)
                        .modifier(SidebarListChrome(
                            shown: .spaces, lists: shownSidebarLists,
                            isPresented: $isShowingSpacesListMenu, titleFrame: $spacesListMenuTitleFrame,
                            select: { selectedTab.wrappedValue = $0 }, footer: tabSidebarFooter))
                } detail: {
                    NavigationStack {
                        if let space = spaceSelection.flatMap(model.space) {
                            SpaceDetailView(space: space, open: openSpacePane)
                                .id(space.id)
                        } else {
                            SpacesEmptyDetail()
                        }
                    }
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
