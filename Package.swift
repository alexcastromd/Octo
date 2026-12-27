// swift-tools-version: 5.9
import PackageDescription

// Só para os testes de lógica (`swift test`): compila apenas os arquivos que não dependem do iOS
// e roda direto no Mac, sem simulador (que leva minutos só para ligar no GitHub Actions).
// O app continua sendo gerado pelo `project.yml`.
let package = Package(
    name: "OctoLogica",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "Octo",
            path: "Sources",
            exclude: ["Assets.xcassets"],
            sources: [
                "Models/DriveItem.swift",
                "Services/AudioFormatInspector.swift",
                "Services/ChannelMix.swift",
                "Services/ChannelMixerTap.swift",
                "Services/ChannelPreset.swift",
                "Services/DriveFileDetails.swift",
                "Services/DriveLibraryIndex.swift",
                "Services/DriveSongs.swift",
                "Services/DriveUploadEngine.swift",
                "Services/DuplicateFinder.swift",
                "Services/DurationFormatter.swift",
                "Services/FLACTagReader.swift",
                "Services/LibraryCleanup.swift",
                "Services/LibraryExport.swift",
                "Services/LibraryGrouping.swift",
                "Services/LibraryIndexStore.swift",
                "Services/LinkedFolders.swift",
                "Services/MP4Dec3Reader.swift",
                "Services/OctoLog.swift",
                "Services/NowPlayingText.swift",
                "Services/PlaybackQueue.swift",
                "Services/PlaybackSessionStore.swift",
                "Services/PlaylistCSV.swift",
                "Services/Playlists.swift",
                "Services/SavedChannelMix.swift",
                "Stems/StemsLibrary.swift",
                "Stems/StemsManifest.swift",
                "Stems/StemsMix.swift",
                "Surround714/Merged714Reader.swift",
                "Surround714/Surround714Pair.swift"
            ]
        ),
        .testTarget(name: "LogicaTests", dependencies: ["Octo"], path: "Tests/Logica")
    ]
)
