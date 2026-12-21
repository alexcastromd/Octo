import XCTest
@testable import Octo

/// Regras da fila e o formato da sessão salva.
final class PlaybackQueueTests: XCTestCase {

    private func track(_ id: String) -> DriveItem {
        DriveItem(id: id, name: "\(id).flac", mimeType: "audio/flac", size: 1, folderName: nil)
    }

    private func ids(_ items: [DriveItem]) -> [String] { items.map(\.id) }

    private func queue(_ ids: [String], at index: Int = 0, repeat mode: PlaybackQueue.RepeatMode = .off) -> PlaybackQueue {
        var q = PlaybackQueue()
        let items = ids.map(track)
        q.restore(items: items, original: items, index: index, isShuffled: false)
        q.repeatMode = mode
        return q
    }

    func testStartKeepsListOrderAndIgnoresFolders() {
        var q = PlaybackQueue()
        let folder = DriveItem(id: "f", name: "Pasta", mimeType: "application/vnd.google-apps.folder", size: nil, folderName: nil)
        let list = [track("a"), track("b"), track("c")]
        q.start(list[1], in: [folder] + list)
        XCTAssertEqual(ids(q.items), ["a", "b", "c"])
        XCTAssertEqual(q.currentIndex, 1)
    }

    func testNextAndPreviousFollowRepeatMode() {
        XCTAssertEqual(queue(["a", "b"], at: 0).nextIndex, 1)
        XCTAssertNil(queue(["a", "b"], at: 1).nextIndex)
        XCTAssertEqual(queue(["a", "b"], at: 1, repeat: .all).nextIndex, 0)
        // "Repetir uma" é tratado no fim da faixa pelo player; o botão "próxima" segue a fila.
        XCTAssertNil(queue(["a", "b"], at: 1, repeat: .one).nextIndex)
        XCTAssertNil(queue(["a", "b"], at: 0).previousIndex)
        XCTAssertEqual(queue(["a", "b", "c"], at: 0, repeat: .all).previousIndex, 2)
        XCTAssertNil(PlaybackQueue().nextIndex)
        // Pular faixa com erro: com uma só, "repetir tudo" voltaria para a mesma que falhou.
        XCTAssertFalse(queue(["a"], repeat: .all).hasNextForAutoSkip)
    }

    func testShuffleKeepsCurrentFirstAndRestoresOriginalOrder() {
        var q = queue(["a", "b", "c", "d"], at: 2)
        let current = q.items[2]
        q.toggleShuffle(current: current)
        XCTAssertEqual(q.items.first?.id, "c")
        XCTAssertEqual(q.currentIndex, 0)
        XCTAssertEqual(Set(ids(q.items)), ["a", "b", "c", "d"])

        q.toggleShuffle(current: current)
        XCTAssertEqual(ids(q.items), ["a", "b", "c", "d"])
        XCTAssertEqual(q.currentIndex, 2)
    }

    func testPlayNextAndAppendMoveInsteadOfDuplicating() {
        var q = queue(["a", "b", "c"])
        q.insertNext(track("c"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "c", "b"])
        q.append(track("c"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "b", "c"])
        q.insertNext(track("a"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "b", "c"], "a faixa atual não entra de novo")
    }

    func testEditingUpNextNeverTouchesCurrentTrack() {
        var q = queue(["a", "b", "c", "d"], at: 1)
        q.moveUpNext(fromOffsets: IndexSet([1]), toOffset: 0)
        XCTAssertEqual(ids(q.items), ["a", "b", "d", "c"])
        q.removeUpNext(atOffsets: IndexSet([0, 5]), currentID: "b")
        XCTAssertEqual(ids(q.items), ["a", "b", "c"])
        XCTAssertEqual(q.currentIndex, 1)
    }

    func testRemovingDeletedTracksFixesIndex() {
        var q = queue(["a", "b", "c", "d"], at: 2)
        q.removeDeleted(localImportIDs: ["a", "c", "d"], currentID: "c")
        XCTAssertEqual(ids(q.items), ["b", "c"], "a atual fica até terminar")
        XCTAssertEqual(q.currentIndex, 1)

        q = queue(["a", "b", "c"], at: 2)
        q.removeDeleted(localImportIDs: ["b", "c"], currentID: nil)
        XCTAssertEqual(q.currentIndex, 0)
    }

    func testHugeQueueIsSavedAroundCurrentTrack() {
        let q = queue((0..<2000).map { "t\($0)" }, at: 1000)
        let snap = q.sessionSnapshot(currentID: "t1000")
        XCTAssertEqual(snap.items.count, 1000)
        XCTAssertEqual(snap.items[snap.index].id, "t1000")
    }

    /// Chave e campos gravados não podem mudar: quem atualizar o app perderia a sessão.
    func testSavedSessionKeepsFormatAndRejectsInvalidData() throws {
        let suite = "PlaybackQueueTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSessionStore(defaults: defaults)

        let session = PlaybackSession(queue: [track("a"), track("b")], originalQueue: [track("b"), track("a")], index: 1, time: 42.5, shuffled: true)
        store.save(session)
        XCTAssertEqual(store.load(), session)

        let data = try XCTUnwrap(defaults.data(forKey: "playerSession.v1"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["queue", "originalQueue", "index", "time", "shuffled"])

        store.save(PlaybackSession(queue: [track("a")], originalQueue: [], index: 3, time: 0, shuffled: false))
        XCTAssertNil(store.load(), "índice fora da fila")
        defaults.set(Data("não é json".utf8), forKey: "playerSession.v1")
        XCTAssertNil(store.load())
    }
}
