import XCTest
@testable import Octo

/// Regras da fila sem player, sem disco e sem espera: cada teste roda em microssegundos.
final class PlaybackQueueTests: XCTestCase {

    private func track(_ id: String) -> DriveItem {
        DriveItem(id: id, name: "\(id).flac", mimeType: "audio/flac", size: 1, folderName: nil)
    }

    private func tracks(_ ids: String...) -> [DriveItem] { ids.map(track) }

    private func ids(_ items: [DriveItem]) -> [String] { items.map(\.id) }

    private func queue(_ ids: [String], at index: Int = 0, repeat mode: PlaybackQueue.RepeatMode = .off) -> PlaybackQueue {
        var q = PlaybackQueue()
        let items = ids.map(track)
        q.restore(items: items, original: items, index: index, isShuffled: false)
        q.repeatMode = mode
        return q
    }

    // MARK: - Começar a tocar

    func testStartInOrderBeginsAtChosenTrack() {
        var q = PlaybackQueue()
        let list = tracks("a", "b", "c")
        q.start(list[1], in: list)
        XCTAssertEqual(ids(q.items), ["a", "b", "c"])
        XCTAssertEqual(q.currentIndex, 1)
        XCTAssertEqual(ids(q.original), ["a", "b", "c"])
    }

    func testStartIgnoresFoldersAndFallsBackToTrackAlone() {
        var q = PlaybackQueue()
        let folder = DriveItem(id: "f", name: "Pasta", mimeType: "application/vnd.google-apps.folder", size: nil, folderName: nil)
        let solo = track("x")
        q.start(solo, in: [folder])
        XCTAssertEqual(ids(q.items), ["x"])
        XCTAssertEqual(q.currentIndex, 0)
    }

    func testStartWithShuffleOnPutsChosenTrackFirstAndKeepsAllTracks() {
        var q = PlaybackQueue()
        q.isShuffled = true
        let list = tracks("a", "b", "c", "d", "e")
        q.start(list[2], in: list)
        XCTAssertEqual(q.items.first?.id, "c")
        XCTAssertEqual(q.currentIndex, 0)
        XCTAssertEqual(Set(ids(q.items)), Set(["a", "b", "c", "d", "e"]))
        XCTAssertEqual(ids(q.original), ["a", "b", "c", "d", "e"])
    }

    func testStartShuffledUsesGivenOrder() {
        var q = PlaybackQueue()
        q.startShuffled(original: tracks("a", "b", "c"), order: tracks("c", "a", "b"))
        XCTAssertTrue(q.isShuffled)
        XCTAssertEqual(ids(q.items), ["c", "a", "b"])
        XCTAssertEqual(ids(q.original), ["a", "b", "c"])
        XCTAssertEqual(q.currentIndex, 0)
    }

    func testRestoreKeepsRepeatMode() {
        var q = PlaybackQueue()
        q.repeatMode = .one
        q.restore(items: tracks("a"), original: tracks("a"), index: 0, isShuffled: true)
        XCTAssertEqual(q.repeatMode, .one)
        XCTAssertTrue(q.isShuffled)
    }

    // MARK: - Próxima e anterior

    func testNextIndexStopsAtEndWithoutRepeat() {
        XCTAssertEqual(queue(["a", "b"], at: 0).nextIndex, 1)
        XCTAssertNil(queue(["a", "b"], at: 1).nextIndex)
    }

    func testNextIndexWrapsWithRepeatAll() {
        XCTAssertEqual(queue(["a", "b"], at: 1, repeat: .all).nextIndex, 0)
    }

    func testNextIndexIgnoresRepeatOne() {
        // "Repetir uma" é tratado no fim da faixa pelo player; o botão "próxima" segue a fila.
        XCTAssertNil(queue(["a", "b"], at: 1, repeat: .one).nextIndex)
    }

    func testNextIndexOnEmptyQueue() {
        XCTAssertNil(PlaybackQueue().nextIndex)
        var q = PlaybackQueue()
        q.repeatMode = .all
        XCTAssertNil(q.nextIndex)
    }

    func testPreviousIndex() {
        XCTAssertEqual(queue(["a", "b"], at: 1).previousIndex, 0)
        XCTAssertNil(queue(["a", "b"], at: 0).previousIndex)
        XCTAssertEqual(queue(["a", "b", "c"], at: 0, repeat: .all).previousIndex, 2)
    }

    func testHasNextForAutoSkip() {
        XCTAssertTrue(queue(["a", "b"], at: 0).hasNextForAutoSkip)
        XCTAssertFalse(queue(["a", "b"], at: 1).hasNextForAutoSkip)
        XCTAssertTrue(queue(["a", "b"], at: 1, repeat: .all).hasNextForAutoSkip)
        // Repetir tudo com uma faixa só voltaria para a mesma que falhou.
        XCTAssertFalse(queue(["a"], at: 0, repeat: .all).hasNextForAutoSkip)
    }

    func testUpNext() {
        XCTAssertEqual(ids(queue(["a", "b", "c"], at: 0).upNext), ["b", "c"])
        XCTAssertEqual(queue(["a", "b", "c"], at: 2).upNext, [])
        XCTAssertEqual(PlaybackQueue().upNext, [])
    }

    // MARK: - Aleatório e repetir

    func testCycleRepeatModeFollowsMusicAppOrder() {
        var q = PlaybackQueue()
        q.cycleRepeatMode()
        XCTAssertEqual(q.repeatMode, .all)
        q.cycleRepeatMode()
        XCTAssertEqual(q.repeatMode, .one)
        q.cycleRepeatMode()
        XCTAssertEqual(q.repeatMode, .off)
    }

    func testToggleShuffleOnKeepsCurrentFirstAndOffRestoresOriginalOrder() {
        var q = queue(["a", "b", "c", "d"], at: 2)
        let current = q.items[2]
        q.toggleShuffle(current: current)
        XCTAssertTrue(q.isShuffled)
        XCTAssertEqual(q.items.first?.id, "c")
        XCTAssertEqual(q.currentIndex, 0)
        XCTAssertEqual(Set(ids(q.items)), Set(["a", "b", "c", "d"]))

        q.toggleShuffle(current: current)
        XCTAssertFalse(q.isShuffled)
        XCTAssertEqual(ids(q.items), ["a", "b", "c", "d"])
        XCTAssertEqual(q.currentIndex, 2)
    }

    func testToggleShuffleWithoutCurrentOnlyFlipsFlag() {
        var q = queue(["a", "b"], at: 0)
        q.toggleShuffle(current: nil)
        XCTAssertTrue(q.isShuffled)
        XCTAssertEqual(ids(q.items), ["a", "b"])
    }

    // MARK: - Editar "A seguir"

    func testInsertNextPlacesAfterCurrentInBothOrders() {
        var q = queue(["a", "b", "c"], at: 0)
        q.insertNext(track("x"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "x", "b", "c"])
        XCTAssertEqual(ids(q.original), ["a", "x", "b", "c"])
    }

    func testInsertNextMovesTrackAlreadyUpcomingInsteadOfDuplicating() {
        var q = queue(["a", "b", "c"], at: 0)
        q.insertNext(track("c"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "c", "b"])
        XCTAssertEqual(ids(q.original), ["a", "c", "b"])
    }

    func testInsertNextIgnoresCurrentTrack() {
        var q = queue(["a", "b"], at: 0)
        q.insertNext(track("a"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "b"])
    }

    func testAppendMovesUpcomingTrackToEnd() {
        var q = queue(["a", "b", "c"], at: 0)
        q.append(track("b"), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "c", "b"])
        XCTAssertEqual(ids(q.original), ["a", "c", "b"])
    }

    func testAppendKeepsAlreadyPlayedCopy() {
        // O que já tocou fica no histórico; a faixa volta a entrar no fim.
        var q = queue(["a", "b", "c"], at: 1)
        q.append(track("a"), currentID: "b")
        XCTAssertEqual(ids(q.items), ["a", "b", "c", "a"])
    }

    func testRemoveUpNextKeepsCurrent() {
        var q = queue(["a", "b", "c", "d"], at: 1)
        q.removeUpNext(atOffsets: IndexSet([0, 1]), currentID: "b")
        XCTAssertEqual(ids(q.items), ["a", "b"])
        XCTAssertEqual(ids(q.original), ["a", "b"])
    }

    func testRemoveUpNextIgnoresOutOfRangeOffsets() {
        var q = queue(["a", "b"], at: 0)
        q.removeUpNext(atOffsets: IndexSet([5]), currentID: "a")
        XCTAssertEqual(ids(q.items), ["a", "b"])
    }

    func testMoveUpNextWithoutShuffleBecomesOriginalOrder() {
        var q = queue(["a", "b", "c", "d"], at: 0)
        q.moveUpNext(fromOffsets: IndexSet([2]), toOffset: 0)
        XCTAssertEqual(ids(q.items), ["a", "d", "b", "c"])
        XCTAssertEqual(ids(q.original), ["a", "d", "b", "c"])
    }

    func testMoveUpNextWithShuffleKeepsOriginalOrder() {
        var q = PlaybackQueue()
        q.startShuffled(original: tracks("a", "b", "c"), order: tracks("c", "a", "b"))
        q.moveUpNext(fromOffsets: IndexSet([1]), toOffset: 0)
        XCTAssertEqual(ids(q.items), ["c", "b", "a"])
        XCTAssertEqual(ids(q.original), ["a", "b", "c"])
    }

    func testMoveUpNextOnEmptyQueueDoesNothing() {
        var q = PlaybackQueue()
        q.moveUpNext(fromOffsets: IndexSet([0]), toOffset: 0)
        XCTAssertTrue(q.isEmpty)
    }

    // MARK: - Faixas que mudaram ou sumiram

    func testRemoveDeletedKeepsCurrentAndFixesIndex() {
        var q = queue(["a", "b", "c", "d"], at: 2)
        q.removeDeleted(localImportIDs: ["a", "c", "d"], currentID: "c")
        XCTAssertEqual(ids(q.items), ["b", "c"])
        XCTAssertEqual(q.currentIndex, 1)
        XCTAssertEqual(ids(q.original), ["b", "c"])
    }

    func testRemoveDeletedClampsIndexWhenCurrentIsUnknown() {
        var q = queue(["a", "b", "c"], at: 2)
        q.removeDeleted(localImportIDs: ["b", "c"], currentID: nil)
        XCTAssertEqual(ids(q.items), ["a"])
        XCTAssertEqual(q.currentIndex, 0)
    }

    func testFilterReportsWhetherSomethingChanged() {
        var q = queue(["a", "b"], at: 0)
        XCTAssertFalse(q.filter(keeping: { _ in true }))
        XCTAssertTrue(q.filter(keeping: { $0.id != "b" }))
        XCTAssertEqual(ids(q.items), ["a"])
        XCTAssertEqual(ids(q.original), ["a"])
    }

    func testReplaceTracksUpdatesBothOrders() {
        var q = queue(["a", "b"], at: 0)
        var edited = track("b")
        edited.metaTitle = "Novo nome"
        q.replaceTracks(["b": edited])
        XCTAssertEqual(q.items[1].metaTitle, "Novo nome")
        XCTAssertEqual(q.original[1].metaTitle, "Novo nome")
    }

    // MARK: - Sessão salva

    func testSessionSnapshotKeepsSmallQueueWhole() {
        let q = queue(["a", "b", "c"], at: 1)
        let snap = q.sessionSnapshot(currentID: "b")
        XCTAssertEqual(ids(snap.items), ["a", "b", "c"])
        XCTAssertEqual(ids(snap.original), ["a", "b", "c"])
        XCTAssertEqual(snap.index, 1)
    }

    func testSessionSnapshotSlicesHugeQueueAroundCurrent() {
        let all = (0..<2000).map { "t\($0)" }
        let q = queue(all, at: 1000)
        let snap = q.sessionSnapshot(currentID: "t1000")
        XCTAssertEqual(snap.items.count, 1000) // 200 antes + 800 a partir da atual
        XCTAssertEqual(snap.items.first?.id, "t800")
        XCTAssertEqual(snap.items[snap.index].id, "t1000")
        // Ordem original grande demais: guarda o mesmo trecho.
        XCTAssertEqual(ids(snap.original), ids(snap.items))
    }
}
