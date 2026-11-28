import AgentStudioCore
import Foundation
import Testing

@testable import AgentStudio

@Suite("IPC terminal recovery outcome witness")
struct TerminalRecoveryOutcomeMarkerTests {
    @Test(
        "Only the final private marker provides replay and resume values",
        arguments: [
            MarkerExample(contents: "replayed=1\nresumed=codex\n", expectedReplay: true, expectedTool: .codex),
            MarkerExample(contents: "replayed=0\nresumed=none\n", expectedReplay: false, expectedTool: nil),
            MarkerExample(contents: "replayed=1\nresumed=unknown\n", expectedReplay: nil, expectedTool: nil),
            MarkerExample(contents: "replayed=1\nresumed=codex", expectedReplay: nil, expectedTool: nil),
            MarkerExample(
                contents: "replayed=1\nresumed=codex\n", expectedReplay: nil, expectedTool: nil,
                fileMode: 0o644),
        ])
    func readsOnlyACompletePrivateWitness(example: MarkerExample) async throws {
        let marker = try #require(await TerminalRecoveryOutcomeMarker.reserve())
        let stage = URL(fileURLWithPath: marker.file.path + ".tmp")
        let files = FileManager.default
        do {
            #expect(
                files.createFile(
                    atPath: stage.path, contents: Data(example.contents.utf8),
                    attributes: [.posixPermissions: example.fileMode]))
            #expect(await marker.read() == nil)

            try files.moveItem(at: stage, to: marker.file)
            let outcome = await marker.read()
            #expect(outcome?.scrollbackReplayed == example.expectedReplay)
            #expect(outcome?.resumedTool == example.expectedTool)
        } catch {
            await marker.discard()
            throw error
        }
        await marker.discard()
        #expect(!files.fileExists(atPath: marker.file.deletingLastPathComponent().path))
    }

    struct MarkerExample: Sendable {
        let contents: String
        let expectedReplay: Bool?
        let expectedTool: DetectedResumeTool?
        var fileMode: Int = 0o600
    }
}
