import Observation
import os
import XCTest
@testable import Octo

@MainActor
final class DownloadProgressStoreTests: XCTestCase {

    func testDownloadProgressStoreUpdatesAndClearsPerTrack() {
        let store = DownloadProgressStore()
        let emissions = OSAllocatedUnfairLock(initialState: 0)

        // `withObservationTracking` dispara uma única vez, na PRÓXIMA mudança: após uma mutação
        // no-op o observador ficava pendente e disparava junto com a mutação seguinte, contando
        // em dobro. Cada observador agora só conta se disparar durante a própria mutação.
        func performTracked(_ mutation: () -> Void) {
            let active = OSAllocatedUnfairLock(initialState: true)
            withObservationTracking {
                _ = store.progressByID
            } onChange: {
                if active.withLock({ $0 }) {
                    emissions.withLock { $0 += 1 }
                }
            }
            mutation()
            active.withLock { $0 = false }
        }

        XCTAssertNil(store.progress(for: "track-1"))
        XCTAssertFalse(store.isDownloading("track-1"))

        performTracked { store.setProgress(0.01, for: "track-1") }
        XCTAssertEqual(store.progress(for: "track-1"), 0.01)
        XCTAssertTrue(store.isDownloading("track-1"))
        XCTAssertEqual(emissions.withLock { $0 }, 1)

        // Repetir o mesmo valor não deve disparar invalidação de observação à toa.
        performTracked { store.setProgress(0.01, for: "track-1") }
        XCTAssertEqual(emissions.withLock { $0 }, 1)

        performTracked { store.setProgress(0.50, for: "track-1") }
        XCTAssertEqual(store.progress(for: "track-1"), 0.50)
        XCTAssertEqual(emissions.withLock { $0 }, 2)

        performTracked { store.clearProgress(for: "track-1") }
        XCTAssertNil(store.progress(for: "track-1"))
        XCTAssertFalse(store.isDownloading("track-1"))
        XCTAssertEqual(emissions.withLock { $0 }, 3)

        // Limpar faixa inexistente é no-op.
        performTracked { store.clearProgress(for: "track-1") }
        XCTAssertEqual(emissions.withLock { $0 }, 3)

        performTracked { store.setProgress(0.25, for: "track-2") }
        performTracked { store.setProgress(0.75, for: "track-3") }
        XCTAssertEqual(store.progressByID.count, 2)
        performTracked { store.clearAll() }
        XCTAssertTrue(store.progressByID.isEmpty)
        XCTAssertEqual(emissions.withLock { $0 }, 6)

        // Limpar dicionário já vazio é no-op.
        performTracked { store.clearAll() }
        XCTAssertEqual(emissions.withLock { $0 }, 6)
    }

    func testOfflineManagerEmitsZeroObjectWillChangeDuringTenTrackProgressTicks() async {
        let offline = OfflineManager()
        // Aguarda a varredura inicial disparada no init() para não interferir na contagem.
        await offline.scanDocumentsFolder()

        let offlineInvalidations = OSAllocatedUnfairLock(initialState: 0)
        let progressStoreInvalidations = OSAllocatedUnfairLock(initialState: 0)

        withObservationTracking {
            _ = offline.libraryRevision
            _ = offline.albums
            _ = offline.downloadedTracks
            _ = offline.libraryTracks
            _ = offline.isScanningLocal
            _ = offline.errorMessage
            _ = offline.importNotice
        } onChange: {
            offlineInvalidations.withLock { $0 += 1 }
        }

        let tracks = (1...10).map { index in
            DriveItem(
                id: "track-\(index)",
                name: "Track \(index).flac",
                mimeType: "audio/flac",
                size: 50_000_000,
                folderName: "Album"
            )
        }

        for track in tracks {
            for percent in 1...99 {
                let fraction = Double(percent) / 100.0
                withObservationTracking {
                    _ = offline.downloadProgressStore.progressByID
                } onChange: {
                    progressStoreInvalidations.withLock { $0 += 1 }
                }
                offline.downloadProgressStore.setProgress(fraction, for: track.id)
                XCTAssertTrue(offline.isDownloading(track))
            }
            withObservationTracking {
                _ = offline.downloadProgressStore.progressByID
            } onChange: {
                progressStoreInvalidations.withLock { $0 += 1 }
            }
            offline.downloadProgressStore.clearProgress(for: track.id)
            XCTAssertFalse(offline.isDownloading(track))
        }

        // Regressão: nenhuma atualização de 1%..99% deve invalidar o OfflineManager compartilhado
        // (evitando redesenhos em OfflineLibraryView, AlbumDetailView, ArtistDetailView,
        // WiFiUploadSheet, QueueView e SettingsView).
        XCTAssertEqual(offlineInvalidations.withLock { $0 }, 0)
        XCTAssertEqual(progressStoreInvalidations.withLock { $0 }, 10 * 100)
    }

    func testCancelDownloadClearsProgressWithoutEmittingOfflineObjectWillChange() async {
        let offline = OfflineManager()
        await offline.scanDocumentsFolder()

        let item = DriveItem(
            id: "cancel-track-1",
            name: "Cancel.flac",
            mimeType: "audio/flac",
            size: 10_000_000,
            folderName: "Album"
        )

        let offlineInvalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = offline.libraryRevision
            _ = offline.albums
            _ = offline.downloadedTracks
            _ = offline.libraryTracks
            _ = offline.isScanningLocal
            _ = offline.errorMessage
            _ = offline.importNotice
        } onChange: {
            offlineInvalidations.withLock { $0 += 1 }
        }

        offline.downloadProgressStore.setProgress(0.42, for: item.id)
        XCTAssertTrue(offline.isDownloading(item))
        XCTAssertEqual(offline.downloadProgressStore.progress(for: item.id), 0.42)

        offline.cancelDownload(for: item)
        XCTAssertFalse(offline.isDownloading(item))
        XCTAssertNil(offline.downloadProgressStore.progress(for: item.id))
        XCTAssertEqual(offlineInvalidations.withLock { $0 }, 0)
    }
}
