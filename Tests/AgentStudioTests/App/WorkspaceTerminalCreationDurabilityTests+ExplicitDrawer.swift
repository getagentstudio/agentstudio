import AgentStudioInfrastructure
import Foundation
import Testing

@testable import AgentStudio
@testable import AgentStudioCore

extension WorkspaceTerminalCreationDurabilityTests {
    @Test("An explicit drawer launch commits its own directory and title and refuses a missing directory")
    func explicitDrawerLaunchCommitsOnlyWhenItsWorkingDirectoryExists() async throws {
        let workspaceId = UUIDv7.generate()
        let fixture = try makeWorkspaceSQLiteBridgeFixture(workspaceId: workspaceId)
        let datastore = try preparedWorkspaceSQLiteDatastore(from: fixture.backend)
        let store = WorkspaceStore(
            identityAtom: WorkspaceIdentityAtom(workspaceId: workspaceId),
            sqliteDatastore: datastore, startsObserving: false)
        let parent = try await store.createTerminalPane(
            metadata: PaneMetadata(launchDirectory: URL(fileURLWithPath: "/"), title: "Parent"),
            placement: .newTab, nameForPane: { _ in "Parent" }, willPublish: { _ in })
        let tabId = try #require(store.tabLayoutAtom.tabContaining(paneId: parent.id)?.id)

        let destination = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let missing = destination.appendingPathComponent(UUIDv7.generate().uuidString, isDirectory: true)
        await #expect(throws: WorkspaceUndoCompositionFailure.invalidComposition) {
            try await store.createTerminalPane(
                metadata: PaneMetadata(title: "Refused"),
                placement: drawerPlacement(tabId: tabId, parentId: parent.id, cwd: missing, title: "Refused"),
                nameForPane: { _ in "Refused" }, willPublish: { _ in })
        }
        #expect(store.paneAtom.paneSnapshot().keys.sorted() == [parent.id])
        #expect(try fixture.coreRepository.fetchPaneGraph(workspaceId: workspaceId).panes.map(\.id) == [parent.id])

        let child = try await store.createTerminalPane(
            metadata: PaneMetadata(title: "Fixture"),
            placement: drawerPlacement(tabId: tabId, parentId: parent.id, cwd: destination, title: "Requested command"),
            nameForPane: { _ in "Fixture" }, willPublish: { _ in })
        let persisted = try #require(
            fixture.coreRepository.fetchPaneGraph(workspaceId: workspaceId).panes.first { $0.id == child.id })

        #expect(child.parentPaneId == parent.id)
        #expect(child.metadata.launchDirectory?.path == destination.path)
        #expect(persisted.metadata.launchDirectory?.path == destination.path)
        #expect(persisted.metadata.title == "Requested command")
        #expect(store.paneAtom.pane(parent.id)?.drawer?.isExpanded == false)
    }

    private func drawerPlacement(tabId: UUID, parentId: UUID, cwd: URL, title: String) -> WorkspaceTerminalPlacement {
        .drawer(
            .init(
                tabID: tabId, parentID: parentId, anchorID: nil, direction: .right, sizingMode: .halveTarget,
                presentation: .background, explicitLaunchDirectory: cwd, explicitTitle: title))
    }
}
