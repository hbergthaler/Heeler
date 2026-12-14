import SwiftUI

extension SpacesTabModel {
    @MainActor init(console: ConsoleStore, shared store: HerdrAppSharedStore?) {
        self.init(
            workspaces: console.workspacesByHost, agents: console.agents, terminals: console.terminals,
            namedSpaces: console.hostNamedSpaces, spaceFolders: console.hostSpaceFolders,
            shared: store?.shared ?? HerdrAppShared(values: [:]),
            machines: store?.machines
                ?? HerdrAppMachines(home: nil, machines: [], hosts: [], overrides: [:]),
            readyHosts: Set(console.hostStatuses.filter { $0.value == .connected }.keys)
                .subtracting(console.hostsAwaitingSnapshot))
    }
}

extension ConsoleView {
    var spacesModel: SpacesTabModel {
        SpacesTabModel(console: console, shared: herdrAppShared)
    }

    func openSpacePane(_ terminal: ConsoleTerminal) {
        selectedTab.wrappedValue = terminal.isAgent ? .agents : .terminals
        selectTerminal(terminal)
        detailDidOpenFromSidebar()
    }

    func showAgents(of row: HerdrAppSpaceList.Row) {
        listPresentation.setSpaceFilter(
            ConsoleSpaceFilter(hostID: row.hostID, workspaceID: row.workspaceID, name: row.name))
        selectedTab.wrappedValue = .agents
        if horizontalSizeClass == .regular {
            // The chip and the filtered list are in the sidebar, which
            // portrait hides until asked: show it, as search does.
            splitVisibilities[.agents, default: ConsoleSplitVisibilityState()].showSidebar()
        } else {
            // A narrow layout lands on the list, not on an Agent left open there.
            clearSelection()
        }
    }

    @ViewBuilder
    func spacesTab() -> some View {
        let model = spacesModel
        Group {
            if usesSidebarNavigation {
                NavigationSplitView {
                    SpacesListView(
                        model: model, selection: $spaceSelection, refresh: refreshSpaces, open: openSpacePane,
                        showAgents: showAgents)
                        .environment(\.isSidebarColumn, true)
                        .modifier(SidebarListChrome(
                            shown: .spaces, lists: shownSidebarLists,
                            isPresented: $isShowingSpacesListMenu, titleFrame: $spacesListMenuTitleFrame,
                            select: { selectedTab.wrappedValue = $0 }, footer: tabSidebarFooter))
                } detail: {
                    NavigationStack {
                        Group {
                            if let spaceSelection {
                                SpacesDestinationView(
                                    destination: spaceSelection, model: model, open: openSpacePane,
                                    showAgents: showAgents)
                            } else {
                                SpacesEmptyDetail()
                            }
                        }
                        .navigationDestination(for: SpacesDestination.self) { destination in
                            SpacesDestinationView(
                                destination: destination, model: model, open: openSpacePane,
                                showAgents: showAgents)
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
                SpacesTabView(
                    model: model, path: spacesPath, refresh: refreshSpaces, open: openSpacePane,
                    showAgents: showAgents)
            }
        }
        // A space's Agent cards take their Host's layout, as the Agents list's do.
        .environment(\.spacesAgentRowLayout, { [console] in console.rowLayout(for: $0) })
        .task { await herdrAppShared?.refreshWhileShown() }
    }

    /// The narrow layout's pages: the sidebar's selection as the one page, or
    /// the pages pushed on the way to it. The page on top becomes the
    /// selection, so the sidebar shows it when the window widens.
    private var spacesPath: Binding<[SpacesDestination]> {
        Binding(
            get: {
                guard let spaceSelection else { return [] }
                return spacePages.last == spaceSelection ? spacePages : [spaceSelection]
            },
            set: { pages in
                spacePages = pages
                spaceSelection = pages.last
            })
    }

    /// Runs when the Spaces tab stops showing, as `leaveGitHub` does, so a
    /// Home that returns neither reselects Spaces nor reopens the old space
    /// in the sidebar or on the narrow stack.
    func leaveSpaces() {
        if isSpacesTabSelected { selectedTab.wrappedValue = shownListTab }
        isShowingSpacesListMenu = false
        spaceSelection = nil
        spacePages = []
    }

    private func refreshSpaces() async {
        await herdrAppShared?.refresh()
    }
}
