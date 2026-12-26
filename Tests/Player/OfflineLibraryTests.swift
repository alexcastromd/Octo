import XCTest
@testable import Octo

/// Biblioteca offline: índice em disco, arquivos apagados e downloads do Drive.
@MainActor
final class OfflineLibraryTests: PlayerTestCase {

    func testScanRemovesTracksWhoseFileDisappeared() async throws {
        var tracks = [try makeTrack("fica"), try makeTrack("sumiu")]
        for i in tracks.indices {
            // Já lidas: a varredura não precisa reabrir as tags.
            tracks[i].metadataVersion = OfflineManager.currentMetadataVersion
            tracks[i].channelCount = 1
            tracks[i].isAtmos = false
        }
        try JSONEncoder().encode(tracks).write(to: dir.appendingPathComponent("library_index.json"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("sumiu.wav"))

        let library = makeOffline()
        defer { library.flushIndex() }
        XCTAssertEqual(library.downloadedTracks.count, 2)
        await library.scanDocumentsFolder()
        XCTAssertEqual(library.downloadedTracks.map(\.id), ["fica"])
    }

    func testFolderDownloadSkipsWhatIsAlreadyHere() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InstantDownload.self]
        InstantDownload.requests = 0
        let library = makeOffline(network: config)
        defer { library.flushIndex() }
        let auth = GoogleAuthService()
        let drive = GoogleDriveService(auth: auth)
        let items = ["a", "b", "c"].map {
            DriveItem(id: $0, name: "\($0).flac", mimeType: "audio/flac", size: 4, folderName: "Pasta")
        }

        await library.download(item: items[0], auth: auth, drive: drive)
        await library.downloadAll(items, auth: auth, drive: drive)

        XCTAssertEqual(Set(library.downloadedTracks.map(\.id)), ["a", "b", "c"])
        XCTAssertEqual(InstantDownload.requests, 3)
    }

    /// Trocar pela versão nova do Drive: mesmo arquivo, sem cópia sobrando e com as edições.
    func testReplacingKeepsEditsAndPath() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InstantDownload.self]
        let library = makeOffline(network: config)
        defer { library.flushIndex() }
        let auth = GoogleAuthService()
        let drive = GoogleDriveService(auth: auth)
        let item = DriveItem(id: "a", name: "a.flac", mimeType: "audio/flac", size: 4, folderName: "Pasta")
        await library.download(item: item, auth: auth, drive: drive)
        library.applyEdits(TrackEdits(title: "Meu título"), to: ["a"])
        let path = library.downloadedTracks.first?.localRelativePath

        var newer = item
        newer.size = 9
        XCTAssertEqual(library.driveStatus(of: newer), .outdated)
        await library.download(item: newer, auth: auth, drive: drive, replacing: true)

        XCTAssertEqual(library.downloadedTracks.count, 1)
        XCTAssertEqual(library.downloadedTracks.first?.localRelativePath, path)
        XCTAssertEqual(library.downloadedTracks.first?.metaTitle, "Meu título")
        let folder = dir.appendingPathComponent("Drive/Pasta")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["a.flac"])
    }

    /// Música que entrou por Wi-Fi/AirDrop é reconhecida no Drive pelo conteúdo e não baixa de novo.
    func testImportedCopyIsRecognizedInDrive() async throws {
        let track = try makeTrack("importada")
        try JSONEncoder().encode([track]).write(to: dir.appendingPathComponent("library_index.json"))
        let library = makeOffline()
        defer { library.flushIndex() }
        let md5 = DriveLibraryIndex.md5(of: dir.appendingPathComponent(track.name))
        let copy = DriveItem(id: "drive", name: "Outro nome.wav", mimeType: "audio/wav", size: track.size, folderName: nil, contentMD5: md5)

        XCTAssertEqual(library.driveStatus(of: copy), .missing)
        await library.linkDriveCopies([copy])
        XCTAssertEqual(library.driveStatus(of: copy), .onPhone)
        XCTAssertNotNil(library.localURL(for: copy))
    }

    /// Singles sem álbum do mesmo artista apareciam todos com a mesma capa.
    func testSinglesWithoutAlbumDoNotShareCover() {
        func key(_ id: String, album: String?) -> String {
            OfflineManager.artworkHashKey(for: DriveItem(
                id: id, name: "\(id).flac", mimeType: "audio/flac", size: 1, folderName: nil,
                metaArtist: "Artista", metaAlbum: album
            ))
        }
        XCTAssertNotEqual(key("a", album: nil), key("b", album: nil))
        XCTAssertEqual(key("a", album: "Disco"), key("b", album: "Disco"))
    }
}

/// Responde qualquer download na hora, sem rede.
private final class InstantDownload: URLProtocol {
    private static let lock = NSLock()
    private static var count = 0
    static var requests: Int {
        get { lock.withLock { count } }
        set { lock.withLock { count = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.count += 1 }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "4"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([0, 1, 2, 3]))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
