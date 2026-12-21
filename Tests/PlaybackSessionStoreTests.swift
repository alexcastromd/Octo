import XCTest
@testable import Octo

final class PlaybackSessionStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "PlaybackSessionStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func track(_ id: String) -> DriveItem {
        DriveItem(id: id, name: "\(id).flac", mimeType: "audio/flac", size: 1, folderName: nil)
    }

    func testSaveAndLoadRoundTrip() {
        let store = PlaybackSessionStore(defaults: defaults)
        let session = PlaybackSession(
            queue: [track("a"), track("b")],
            originalQueue: [track("b"), track("a")],
            index: 1,
            time: 42.5,
            shuffled: true
        )
        store.save(session)
        XCTAssertEqual(store.load(), session)
        XCTAssertEqual(store.load()?.currentTrack?.id, "b")
    }

    func testLoadRejectsIndexOutsideQueue() {
        let store = PlaybackSessionStore(defaults: defaults)
        store.save(PlaybackSession(queue: [track("a")], originalQueue: [], index: 3, time: 0, shuffled: false))
        XCTAssertNil(store.load())
    }

    func testLoadWithoutSessionOrWithGarbage() {
        let store = PlaybackSessionStore(defaults: defaults)
        XCTAssertNil(store.load())
        defaults.set(Data("não é json".utf8), forKey: PlaybackSessionStore.key)
        XCTAssertNil(store.load())
    }

    /// O formato gravado não pode mudar: quem atualizar o app perderia a sessão.
    func testKeepsStoredFormatKeys() throws {
        let store = PlaybackSessionStore(defaults: defaults)
        store.save(PlaybackSession(queue: [track("a")], originalQueue: [track("a")], index: 0, time: 1, shuffled: false))
        XCTAssertEqual(PlaybackSessionStore.key, "playerSession.v1")
        let data = try XCTUnwrap(defaults.data(forKey: "playerSession.v1"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["queue", "originalQueue", "index", "time", "shuffled"])
    }
}
