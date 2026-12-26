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
        var q = queue((0..<2000).map { "t\($0)" }, at: 1000)
        let window = q.sessionWindow
        XCTAssertEqual(window, 800..<1800)

        q.currentIndex = 1500
        XCTAssertTrue(q.sessionWindowStillFits(window))
        q.currentIndex = 1700
        XCTAssertFalse(q.sessionWindowStillFits(window), "perto do fim do trecho: grava o seguinte")
        q.currentIndex = 10
        XCTAssertFalse(q.sessionWindowStillFits(window))
    }

    func testOptimizedEditsKeepSemanticsAcrossSharedShuffledAndDuplicateOrders() {
        // Sem aleatório: items e original dividem buffer e seguem iguais após edições.
        var shared = PlaybackQueue()
        let list = ["a", "b", "c", "d", "e"].map(track)
        shared.start(list[1], in: list)
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        shared.insertNext(track("e"), currentID: "b")
        XCTAssertEqual(ids(shared.items), ["a", "b", "e", "c", "d"])
        XCTAssertEqual(ids(shared.original), ["a", "b", "e", "c", "d"])
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        shared.append(track("c"), currentID: "b")
        XCTAssertEqual(ids(shared.items), ["a", "b", "e", "d", "c"])
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        shared.moveUpNext(fromOffsets: IndexSet([2]), toOffset: 0)
        XCTAssertEqual(ids(shared.items), ["a", "b", "c", "e", "d"])
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        shared.removeUpNext(atOffsets: IndexSet([1]), currentID: "b")
        XCTAssertEqual(ids(shared.items), ["a", "b", "c", "d"])
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        var edited = track("d")
        edited.metaTitle = "Atualizada"
        shared.replaceTracks(["d": edited])
        XCTAssertEqual(shared.items.last?.metaTitle, "Atualizada")
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        shared.removeDeleted(localImportIDs: ["a", "b"], currentID: "b")
        XCTAssertEqual(ids(shared.items), ["b", "c", "d"])
        XCTAssertEqual(shared.currentIndex, 0)
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        XCTAssertFalse(shared.filter { $0.id != "inexistente" })
        XCTAssertTrue(shared.filter { $0.id != "c" })
        XCTAssertEqual(ids(shared.items), ["b", "d"])
        XCTAssertTrue(PlaybackQueue.hasSameStorage(shared.items, shared.original))

        // Com aleatório: items e original ficam independentes e ambos são atualizados.
        var shuffled = PlaybackQueue()
        shuffled.restore(
            items: ["a", "b", "c", "d"].map(track),
            original: ["d", "c", "b", "a"].map(track),
            index: 1,
            isShuffled: true
        )
        shuffled.insertNext(track("d"), currentID: "b")
        XCTAssertEqual(ids(shuffled.items), ["a", "b", "d", "c"])
        XCTAssertEqual(ids(shuffled.original), ["d", "c", "b", "d", "a"])
        shuffled.moveUpNext(fromOffsets: IndexSet([1]), toOffset: 0)
        XCTAssertEqual(ids(shuffled.items), ["a", "b", "c", "d"])
        XCTAssertEqual(ids(shuffled.original), ["d", "c", "b", "d", "a"], "reordenar no aleatório não muda a ordem original")
        shuffled.removeDeleted(localImportIDs: ["c"], currentID: "b")
        XCTAssertEqual(ids(shuffled.items), ["a", "b", "d"])
        XCTAssertEqual(ids(shuffled.original), ["d", "b", "d", "a"])

        // ID duplicado antes da atual e em "A seguir" (incluindo cópia da atual): mantém a atual em original.
        var dup = queue(["x", "b", "c", "b", "x"], at: 1)
        dup.removeUpNext(atOffsets: IndexSet([1, 2]), currentID: "b")
        XCTAssertEqual(ids(dup.items), ["x", "b", "c"])
        XCTAssertEqual(ids(dup.original), ["b", "c", "b"], "remove x de original mas preserva b (faixa atual)")
    }
}

/// Sessão salva: posição no `UserDefaults`, fila num arquivo.
@MainActor
final class PlaybackSessionStoreTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("PlaybackQueue.json") }

    override func setUp() async throws {
        suite = "PlaybackSessionStoreTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func track(_ id: String) -> DriveItem {
        DriveItem(id: id, name: "\(id).flac", mimeType: "audio/flac", size: 1, folderName: nil)
    }

    private func queue(_ ids: [String], original: [String]? = nil, at index: Int = 0) -> PlaybackQueue {
        var q = PlaybackQueue()
        q.restore(items: ids.map(track), original: (original ?? ids).map(track), index: index, isShuffled: original != nil)
        return q
    }

    /// Um store novo = app reaberto.
    private func makeStore() -> PlaybackSessionStore { PlaybackSessionStore(defaults: defaults, directory: dir) }

    func testReopensWhereItStopped() {
        makeStore().save(queue(["b", "a", "c"], original: ["a", "b", "c"], at: 1), current: track("a"), time: 42.5)

        XCTAssertEqual(makeStore().load(), PlaybackSession(
            queue: ["b", "a", "c"].map(track), originalQueue: ["a", "b", "c"].map(track),
            index: 1, time: 42.5, shuffled: true
        ))
    }

    /// Pausar e trocar de música não podem regravar a fila inteira.
    func testQueueIsWrittenOnlyWhenItChanges() throws {
        var q = queue(["a", "b"])
        makeStore().save(q, current: track("a"), time: 1)

        let store = makeStore()
        let restored = try XCTUnwrap(store.load())
        q.restore(items: restored.queue, original: restored.originalQueue, index: 1, isShuffled: false)
        let before = try Data(contentsOf: file)
        store.save(q, current: track("b"), time: 9)
        store.flush()
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(makeStore().load()?.currentTrack?.id, "b")
        XCTAssertEqual(makeStore().load()?.time, 9)

        q.append(track("c"), currentID: "b")
        store.save(q, current: track("b"), time: 10)
        XCTAssertEqual(makeStore().load()?.queue.map(\.id), ["a", "b", "c"])
    }

    func testHugeQueueKeepsCurrentTrackWhenReopened() throws {
        let q = queue((0..<2000).map { "t\($0)" }, at: 1000)
        makeStore().save(q, current: track("t1000"), time: 5)

        let session = try XCTUnwrap(makeStore().load())
        XCTAssertEqual(session.queue.count, 1000)
        XCTAssertEqual(session.currentTrack?.id, "t1000")
    }

    /// App encerrado antes de a fila ser gravada, ou arquivo estragado: ao menos a música volta.
    func testMissingOrBrokenQueueStillReturnsTheTrack() throws {
        let store = makeStore()
        store.save(queue(["a", "b"], at: 1), current: track("b"), time: 7)
        store.flush()

        try Data("não é json".utf8).write(to: file)
        XCTAssertEqual(makeStore().load()?.queue.map(\.id), ["b"])
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(makeStore().load()?.time, 7)
    }

    /// Quem atualizar o app continua de onde parou; o pacote antigo sai do `UserDefaults`.
    func testOldSessionIsReadAndThenReplaced() throws {
        let json = """
        {"queue":[{"id":"a","name":"a.flac","mimeType":"audio/flac","isLocalImport":false},
        {"id":"b","name":"b.flac","mimeType":"audio/flac","isLocalImport":false}],
        "originalQueue":[],"index":1,"time":42.5,"shuffled":false}
        """
        defaults.set(Data(json.utf8), forKey: "playerSession.v1")
        let store = makeStore()
        let old = try XCTUnwrap(store.load())
        XCTAssertEqual(old.currentTrack?.id, "b")
        XCTAssertEqual(old.time, 42.5)

        store.save(queue(["a", "b"], at: 1), current: track("b"), time: 50)
        store.flush()
        XCTAssertNil(defaults.data(forKey: "playerSession.v1"))
        XCTAssertEqual(makeStore().load()?.time, 50)
    }

    func testInvalidSessionIsIgnored() {
        XCTAssertNil(makeStore().load())
        defaults.set(Data("não é json".utf8), forKey: PlaybackSessionStore.key)
        XCTAssertNil(makeStore().load())
    }
}
