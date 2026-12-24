import Foundation
import UIKit

/// A fila de um player, para a mesma tela "Fila" servir ao player principal e ao de stems.
@MainActor
protocol PlayerQueue: AnyObject {
    var queueCurrent: DriveItem? { get }
    var queueArtwork: UIImage? { get }
    var upNext: [DriveItem] { get }
    var isPlaying: Bool { get }
    var isShuffled: Bool { get }
    var repeatMode: PlaybackQueue.RepeatMode { get }

    func toggleShuffle()
    func cycleRepeatMode()
    func playUpNext(offset: Int)
    func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int)
    func removeUpNext(atOffsets offsets: IndexSet)
}

extension PlayerQueue {
    /// Tira tudo de "A seguir"; a música atual continua.
    func clearUpNext() {
        removeUpNext(atOffsets: IndexSet(integersIn: 0..<upNext.count))
    }
}

extension AudioPlayerManager: PlayerQueue {
    var queueCurrent: DriveItem? { currentTrack }
    var queueArtwork: UIImage? { currentArtwork }
    func playUpNext(offset: Int) { Task { await jumpToUpNext(offset: offset) } }
}
