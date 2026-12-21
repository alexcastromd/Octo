import AudioToolbox
import SwiftUI
import UIKit
import XCTest
@testable import Octo

final class OctoCoreTests: XCTestCase {

    // MARK: - dec3 / Dolby Atmos

    func testParseDec3CommonEAC3WithoutJOC() {
        // 13-bit data_rate + 3-bit num_ind_sub (0) = 2 bytes
        // ind_sub 0: fscod(2)+bsid(5)+asvc(1) | bsmod(3)+acmod(3)+lfeon(1)+reserved(1) | num_dep_sub(4)+reserved(1)+pad = 3 bytes
        let payload: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00]
        let parsed = AudioFormatInspector.parseDec3(payload)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.isJOC, false)
        XCTAssertEqual(parsed?.complexity, 0)
    }

    func testParseDec3WithJOCAtmos() {
        // 5 bytes base + 1 byte (7 reserved + 1 flag=1) + 1 byte complexity (16)
        let payload: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 16]
        let parsed = AudioFormatInspector.parseDec3(payload)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.isJOC, true)
        XCTAssertEqual(parsed?.complexity, 16)
    }

    func testParseDec3FlagZeroIsNotJOC() {
        let payload: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 16]
        let parsed = AudioFormatInspector.parseDec3(payload)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.isJOC, false)
    }

    func testParseDec3TruncatedReturnsNil() {
        XCTAssertNil(AudioFormatInspector.parseDec3([0x00, 0x00]))
    }

    func testFindDec3TagInMagicCookieAndEdgeCases() {
        let tag: [UInt8] = [0x64, 0x65, 0x63, 0x33] // "dec3"
        let atmosPayload: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 16]

        // Tag precedida por cabeçalho de caixa no magic cookie.
        let cookieWithHeader: [UInt8] = [0x00, 0x00, 0x00, 0x0F] + tag + atmosPayload
        let offset = AudioFormatInspector.find(tag, in: cookieWithHeader)
        XCTAssertEqual(offset, 4)
        if let offset {
            let extracted = Array(cookieWithHeader[(offset + 4)...])
            let parsed = AudioFormatInspector.parseDec3(extracted)
            XCTAssertEqual(parsed?.isJOC, true)
            XCTAssertEqual(parsed?.complexity, 16)
        }

        // Tag no início (índice 0) e no fim exato do buffer.
        XCTAssertEqual(AudioFormatInspector.find(tag, in: tag + [0xAA]), 0)
        XCTAssertEqual(AudioFormatInspector.find(tag, in: [0x01, 0x02] + tag), 2)

        // Múltiplas ocorrências devolvem a primeira.
        XCTAssertEqual(AudioFormatInspector.find(tag, in: [0xFF] + tag + [0x00] + tag), 1)

        // Ausente, needle vazia, haystack vazio ou needle maior que haystack.
        XCTAssertNil(AudioFormatInspector.find(tag, in: [0x64, 0x65, 0x63, 0x34, 0x00]))
        XCTAssertNil(AudioFormatInspector.find([], in: cookieWithHeader))
        XCTAssertNil(AudioFormatInspector.find([], in: []))
        XCTAssertNil(AudioFormatInspector.find(tag, in: []))
        XCTAssertNil(AudioFormatInspector.find(tag, in: [0x64, 0x65, 0x63]))
    }

    // MP4 mínimo em memória: ftyp + moov › trak › mdia › minf › stbl › stsd › ec-3 › dec3.
    private func mp4Box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let size = body.count + 8
        return [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
            + Array(type.utf8) + body
    }

    private func sampleMP4(entry: [UInt8]) -> [UInt8] {
        let stsd = mp4Box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + entry)
        let trak = mp4Box("trak", mp4Box("mdia", mp4Box("minf", mp4Box("stbl", stsd))))
        return mp4Box("ftyp", Array("M4A ".utf8)) + mp4Box("moov", trak)
    }

    /// Lê o MP4 em memória como se fossem pedidos de faixa (Range) ao servidor.
    private func dec3(in file: [UInt8]) async -> [UInt8]? {
        await MP4Dec3Reader.findDec3 { start, end in
            guard start < file.count else { return nil }
            return (Array(file[start...min(end, file.count - 1)]), file.count)
        }
    }

    func testMP4Dec3ReaderFindsValidBox() async {
        let atmos: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 16]
        let file = sampleMP4(entry: mp4Box("ec-3", [UInt8](repeating: 0, count: 28) + mp4Box("dec3", atmos)))
        let payload = await dec3(in: file)
        XCTAssertEqual(payload, atmos)
    }

    func testMP4Dec3ReaderMissingBoxReturnsNil() async {
        let file = sampleMP4(entry: mp4Box("mp4a", [UInt8](repeating: 0, count: 28)))
        let payload = await dec3(in: file)
        XCTAssertNil(payload)
    }

    // MARK: - AudioChannelLayout bounds

    private func writeUInt32(_ value: UInt32, at offset: Int, into bytes: inout [UInt8]) {
        withUnsafeBytes(of: value) { src in
            for i in 0..<src.count where offset + i < bytes.count {
                bytes[offset + i] = src[i]
            }
        }
    }

    /// Monta um buffer de AudioChannelLayout com tamanho controlado para validar limites de leitura.
    private func withRawChannelLayoutBuffer<T>(
        tag: AudioChannelLayoutTag,
        bitmap: UInt32 = 0,
        numberOfDescriptions: UInt32,
        labels: [AudioChannelLabel] = [],
        byteSize: Int? = nil,
        _ body: (UnsafePointer<AudioChannelLayout>, Int) -> T
    ) -> T {
        let headerSize = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelDescriptions) ?? 12
        let descStride = MemoryLayout<AudioChannelDescription>.stride
        let fullSize = headerSize + labels.count * descStride
        let actualSize = byteSize ?? fullSize
        let allocSize = max(actualSize, 1)

        var bytes = [UInt8](repeating: 0, count: fullSize)
        writeUInt32(tag, at: 0, into: &bytes)
        writeUInt32(bitmap, at: 4, into: &bytes)
        writeUInt32(numberOfDescriptions, at: 8, into: &bytes)
        for (i, label) in labels.enumerated() {
            writeUInt32(label, at: headerSize + i * descStride, into: &bytes)
        }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: allocSize,
            alignment: MemoryLayout<AudioChannelLayout>.alignment
        )
        defer { raw.deallocate() }
        _ = raw.initializeMemory(as: UInt8.self, repeating: 0, count: allocSize)

        let copyCount = min(actualSize, fullSize)
        if copyCount > 0 {
            bytes.withUnsafeBytes { src in
                if let srcBase = src.baseAddress {
                    raw.copyMemory(from: srcBase, byteCount: copyCount)
                }
            }
        }

        let ptr = UnsafeRawPointer(raw).assumingMemoryBound(to: AudioChannelLayout.self)
        return body(ptr, actualSize)
    }

    func testChannelLabelsValidMultichannelDescriptions() {
        let rawLabels: [AudioChannelLabel] = [1, 2, 3, 4, 5, 6]
        let result = withRawChannelLayoutBuffer(
            tag: kAudioChannelLayoutTag_UseChannelDescriptions,
            numberOfDescriptions: UInt32(rawLabels.count),
            labels: rawLabels
        ) { ptr, size in
            AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 6)
        }
        XCTAssertEqual(result, ["L", "R", "C", "LFE", "Ls", "Rs"])
    }

    func testChannelLabelsTwelveByteTagAndBitmapLayoutsSucceed() {
        // Layouts só com tag ou bitmap têm 12 bytes (menores que MemoryLayout<AudioChannelLayout>.size).
        let atmos = withRawChannelLayoutBuffer(
            tag: kAudioChannelLayoutTag_Atmos_5_1_4,
            numberOfDescriptions: 0,
            byteSize: 12
        ) { ptr, size in
            AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 10)
        }
        XCTAssertEqual(atmos, ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf", "Ltb", "Rtb"])

        // Máscara WAVE 5.1: L (0), R (1), C (2), LFE (3), Ls (4), Rs (5) = 0x3F.
        let bitmap = withRawChannelLayoutBuffer(
            tag: kAudioChannelLayoutTag_UseChannelBitmap,
            bitmap: 0x3F,
            numberOfDescriptions: 0,
            byteSize: 12
        ) { ptr, size in
            AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 6)
        }
        XCTAssertEqual(bitmap, ["L", "R", "C", "LFE", "Ls", "Rs"])
    }

    func testChannelLabelsTruncatedDescriptionsReturnNil() {
        let headerSize = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelDescriptions) ?? 12
        let descStride = MemoryLayout<AudioChannelDescription>.stride
        let rawLabels: [AudioChannelLabel] = [1, 2, 3, 4, 5, 6]

        // Declara 6 descritores, mas o buffer só tem espaço para 2.
        let shortResult = withRawChannelLayoutBuffer(
            tag: kAudioChannelLayoutTag_UseChannelDescriptions,
            numberOfDescriptions: 6,
            labels: rawLabels,
            byteSize: headerSize + 2 * descStride
        ) { ptr, size in
            AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 6)
        }
        XCTAssertNil(shortResult)

        // Um byte a menos do que o necessário para os 6 descritores.
        let offByOneResult = withRawChannelLayoutBuffer(
            tag: kAudioChannelLayoutTag_UseChannelDescriptions,
            numberOfDescriptions: 6,
            labels: rawLabels,
            byteSize: headerSize + 6 * descStride - 1
        ) { ptr, size in
            AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 6)
        }
        XCTAssertNil(offByOneResult)
    }

    func testChannelLabelsOversizedDescriptionCountAndOverflowReturnNil() {
        let result = withRawChannelLayoutBuffer(
            tag: kAudioChannelLayoutTag_UseChannelDescriptions,
            numberOfDescriptions: UInt32.max,
            labels: [1, 2]
        ) { ptr, size in
            AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 2)
        }
        XCTAssertNil(result)

        let stride = MemoryLayout<AudioChannelDescription>.stride
        XCTAssertNil(AudioFormatInspector.channelDescriptionsByteLength(count: Int.max))
        XCTAssertNil(AudioFormatInspector.channelDescriptionsByteLength(count: Int.max / stride + 1))
        XCTAssertNil(AudioFormatInspector.channelDescriptionsByteLength(count: Int.max / stride, headerOffset: stride))
        XCTAssertNil(AudioFormatInspector.channelDescriptionsByteLength(count: -1))
    }

    func testChannelLabelsBufferSmallerThanHeaderReturnsNil() {
        for smallSize in [-1, 0, 4, 11] {
            let result = withRawChannelLayoutBuffer(
                tag: kAudioChannelLayoutTag_UseChannelDescriptions,
                numberOfDescriptions: 2,
                labels: [1, 2],
                byteSize: smallSize
            ) { ptr, size in
                AudioFormatInspector.channelLabels(for: ptr, byteSize: size, count: 2)
            }
            XCTAssertNil(result, "Esperava nil para byteSize=\(smallSize)")
        }
    }

    // MARK: - AudioStreamInfo / verdict / Atmos

    func testVerdictLoadingWhenNotInspected() {
        let info = AudioStreamInfo()
        XCTAssertEqual(info.verdictLevel, .loading)
    }

    func testVerdictStereo() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 2
        info.outputChannels = 2
        XCTAssertEqual(info.verdictLevel, .stereo)
        XCTAssertFalse(info.isMultichannelOrAtmos)
    }

    func testVerdictTrueMultichannel() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 8
        info.outputChannels = 8
        XCTAssertEqual(info.verdictLevel, .trueMultichannel)
    }

    func testVerdictSpatialVirtualized() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 6
        info.outputChannels = 2
        info.isAtmosJOC = true
        info.isSpatialAudioEnabled = true
        info.appSpatialOff = false
        XCTAssertEqual(info.verdictLevel, .spatialVirtualized)
        XCTAssertFalse(info.spatialAllowedWithoutSystemReport)
    }

    func testSpatialAllowedWithoutSystemReportOnSpeakers() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 6
        info.outputChannels = 2
        info.isAtmosJOC = true
        info.isSpatialAudioEnabled = false
        info.appSpatialOff = false
        XCTAssertEqual(info.verdictLevel, .downmixed)
        XCTAssertTrue(info.spatialAllowedWithoutSystemReport)
    }

    func testSpatialOffInAppIsNotWithoutSystemReport() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 6
        info.outputChannels = 2
        info.isAtmosJOC = true
        info.isSpatialAudioEnabled = false
        info.appSpatialOff = true
        XCTAssertEqual(info.verdictLevel, .downmixed)
        XCTAssertFalse(info.spatialAllowedWithoutSystemReport)
    }

    func testAtmosWithReportedTwoChannelsStillCountsAsMultichannelOrAtmos() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 2
        info.outputChannels = 2
        info.isAtmosJOC = true
        XCTAssertTrue(info.isMultichannelOrAtmos)
        XCTAssertEqual(info.verdictLevel, .downmixed)
        XCTAssertTrue(info.spatialAllowedWithoutSystemReport)
    }

    func testAtmosWithZeroReportedChannelsDoesNotBecomeTrueMultichannel() {
        var info = AudioStreamInfo()
        info.isInspected = true
        info.sourceChannels = 0
        info.outputChannels = 2
        info.isAtmosJOC = true
        XCTAssertTrue(info.isMultichannelOrAtmos)
        XCTAssertEqual(info.verdictLevel, .downmixed)
    }

    // MARK: - DriveItem

    func testDriveItemIsMP4Container() {
        func item(name: String) -> DriveItem {
            DriveItem(id: name, name: name, mimeType: "audio/mp4", size: nil, folderName: nil)
        }
        XCTAssertTrue(item(name: "a.m4a").isMP4Container)
        XCTAssertTrue(item(name: "b.mp4").isMP4Container)
        XCTAssertTrue(item(name: "c.m4v").isMP4Container)
        XCTAssertTrue(item(name: "d.mov").isMP4Container)
        XCTAssertFalse(item(name: "e.flac").isMP4Container)
    }

    // MARK: - ArtworkTint

    func testArtworkTintReadableReturnsNilForGray() {
        let gray = Color(red: 0.5, green: 0.5, blue: 0.5)
        XCTAssertNil(ArtworkTint.readable(gray, dark: true))
        XCTAssertNil(ArtworkTint.readable(gray, dark: false))
    }

    func testArtworkTintStableSRGBAndReadablePreserveColor() {
        let orange = Color(hue: 0.06, saturation: 0.8, brightness: 0.5)
        let stable = ArtworkTint.stableSRGB(orange)
        let darkReadable = ArtworkTint.readable(stable, dark: true)
        let lightReadable = ArtworkTint.readable(stable, dark: false)
        XCTAssertNotNil(darkReadable)
        XCTAssertNotNil(lightReadable)

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(UIColor(darkReadable!).getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertGreaterThan(r, g)
        XCTAssertGreaterThan(g, b)
    }

    func testArtworkTintResolvedSRGBAdaptsToEnvironment() {
        let dynamic = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)
                : UIColor(red: 0.1, green: 0.2, blue: 0.9, alpha: 1)
        })

        var lightEnv = EnvironmentValues()
        lightEnv.colorScheme = .light
        var darkEnv = EnvironmentValues()
        darkEnv.colorScheme = .dark

        let lightResolved = ArtworkTint.resolvedSRGB(dynamic, in: lightEnv).resolve(in: lightEnv)
        let darkResolved = ArtworkTint.resolvedSRGB(dynamic, in: darkEnv).resolve(in: darkEnv)

        XCTAssertGreaterThan(lightResolved.blue, lightResolved.red)
        XCTAssertGreaterThan(darkResolved.red, darkResolved.blue)
    }

    // MARK: - SleekScrubBar accessibility

    func testSleekScrubBarClampsDurationAndValue() {
        XCTAssertEqual(SleekScrubBar.clampedDuration(210), 210)
        XCTAssertEqual(SleekScrubBar.clampedDuration(0), 0)
        XCTAssertEqual(SleekScrubBar.clampedDuration(-5), 0)
        XCTAssertEqual(SleekScrubBar.clampedDuration(.nan), 0)
        XCTAssertEqual(SleekScrubBar.clampedDuration(.infinity), 0)

        XCTAssertEqual(SleekScrubBar.clampedValue(-10, duration: 210), 0)
        XCTAssertEqual(SleekScrubBar.clampedValue(500, duration: 210), 210)
        XCTAssertEqual(SleekScrubBar.clampedValue(.nan, duration: 210), 0)
        XCTAssertEqual(SleekScrubBar.clampedValue(50, duration: 0), 0)
    }

    func testSleekScrubBarAdjustableActionClampsAndHandlesNonFiniteDuration() {
        XCTAssertEqual(SleekScrubBar.adjustedValue(current: 0, duration: 0, direction: .increment), 0)
        XCTAssertEqual(SleekScrubBar.adjustedValue(current: 10, duration: .nan, direction: .increment), 0)
        XCTAssertEqual(SleekScrubBar.adjustedValue(current: 10, duration: .infinity, direction: .decrement), 0)

        XCTAssertEqual(SleekScrubBar.adjustedValue(current: 100, duration: 210, direction: .increment), 110)
        XCTAssertEqual(SleekScrubBar.adjustedValue(current: 205, duration: 210, direction: .increment), 210)
        XCTAssertEqual(SleekScrubBar.adjustedValue(current: 4, duration: 210, direction: .decrement), 0)

        XCTAssertEqual(SleekScrubBar.formatAccessibilityTime(210), "3:30")
        XCTAssertEqual(SleekScrubBar.formatAccessibilityTime(0), "0:00")
        XCTAssertEqual(SleekScrubBar.formatAccessibilityTime(.nan), "0:00")
    }

    // MARK: - DurationFormatter

    func testDurationFormatterClockAndRounded() {
        XCTAssertEqual(DurationFormatter.clock(0), "0:00")
        XCTAssertEqual(DurationFormatter.clock(-1), "0:00")
        XCTAssertEqual(DurationFormatter.clock(-0.4), "0:00")
        XCTAssertEqual(DurationFormatter.clock(.nan), "0:00")
        XCTAssertEqual(DurationFormatter.clock(.infinity), "0:00")
        XCTAssertEqual(DurationFormatter.clock(-.infinity), "0:00")

        XCTAssertEqual(DurationFormatter.rounded(0), "0:00")
        XCTAssertEqual(DurationFormatter.rounded(-1), "0:00")
        XCTAssertEqual(DurationFormatter.rounded(-0.4), "0:00")
        XCTAssertEqual(DurationFormatter.rounded(.nan), "0:00")
        XCTAssertEqual(DurationFormatter.rounded(.infinity), "0:00")
        XCTAssertEqual(DurationFormatter.rounded(-.infinity), "0:00")

        XCTAssertEqual(DurationFormatter.clock(59.9), "0:59")
        XCTAssertEqual(DurationFormatter.clock(210.7), "3:30")
        XCTAssertEqual(DurationFormatter.clock(3661.8), "61:01")

        XCTAssertEqual(DurationFormatter.rounded(59.4), "0:59")
        XCTAssertEqual(DurationFormatter.rounded(59.5), "1:00")
        XCTAssertEqual(DurationFormatter.rounded(210.7), "3:31")
        XCTAssertEqual(DurationFormatter.rounded(3661.6), "61:02")
    }

    // MARK: - LinkedFoldersManager

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OctoLinkedFoldersTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    func testLinkSameNamedFoldersFromDistinctParentsKeepsBoth() throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        let dirA = root.appendingPathComponent("AlbumA/CD1", isDirectory: true)
        let dirB = root.appendingPathComponent("AlbumB/CD1", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)

        let manager = LinkedFoldersManager(
            storeURL: root.appendingPathComponent("linked.json"),
            documentsDir: root.appendingPathComponent("Documents", isDirectory: true)
        )

        manager.link(dirA)
        manager.link(dirB)

        XCTAssertEqual(manager.folders.count, 2)
        XCTAssertEqual(manager.folders.map(\.name), ["CD1", "CD1"])
        XCTAssertNotEqual(manager.folders[0].id, manager.folders[1].id)

        // Revincular o mesmo caminho atualiza o bookmark no lugar sem duplicar.
        let originalID = manager.folders[0].id
        manager.link(dirA)
        XCTAssertEqual(manager.folders.count, 2)
        XCTAssertEqual(manager.folders[0].id, originalID)
    }

    @MainActor
    func testLinkIgnoresUnresolvableExistingBookmark() throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        let storeURL = root.appendingPathComponent("linked.json")
        let broken = LinkedFolder(id: UUID(), name: "CD1", bookmark: Data("bookmark-corrompido".utf8))
        try JSONEncoder().encode([broken]).write(to: storeURL, options: .atomic)

        let validDir = root.appendingPathComponent("AlbumA/CD1", isDirectory: true)
        try fm.createDirectory(at: validDir, withIntermediateDirectories: true)

        let manager = LinkedFoldersManager(
            storeURL: storeURL,
            documentsDir: root.appendingPathComponent("Documents", isDirectory: true)
        )
        manager.link(validDir)

        XCTAssertEqual(manager.folders.count, 2)
        XCTAssertNil(manager.errorMessage)
        XCTAssertEqual(manager.folders[0].id, broken.id)
        XCTAssertNotEqual(manager.folders[1].id, broken.id)
    }

    @MainActor
    func testDestinationIsolatesSameNamedFoldersAndPreservesParentFolderName() throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        let dirA = root.appendingPathComponent("AlbumA/CD1", isDirectory: true)
        let dirB = root.appendingPathComponent("AlbumB/CD1", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)

        let docsDir = root.appendingPathComponent("Documents", isDirectory: true)
        let manager = LinkedFoldersManager(
            storeURL: root.appendingPathComponent("linked.json"),
            documentsDir: docsDir
        )
        manager.link(dirA)
        manager.link(dirB)

        let entry = LinkedEntry(relativePath: "01 Faixa.flac", name: "01 Faixa.flac", isFolder: false, size: nil, isCloudOnly: false)
        let destA = manager.destination(for: entry, in: manager.folders[0])
        let destB = manager.destination(for: entry, in: manager.folders[1])

        XCTAssertNotEqual(destA, destB)
        XCTAssertTrue(destA.path.contains("/iCloud/\(manager.folders[0].id.uuidString)/CD1/01 Faixa.flac"))
        XCTAssertTrue(destB.path.contains("/iCloud/\(manager.folders[1].id.uuidString)/CD1/01 Faixa.flac"))
        XCTAssertEqual(destA.deletingLastPathComponent().lastPathComponent, "CD1")
        XCTAssertEqual(destB.deletingLastPathComponent().lastPathComponent, "CD1")
    }

    @MainActor
    func testIsImportedFallsBackToLegacyPathOnlyWhenNameIsUnique() throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        let dirA = root.appendingPathComponent("AlbumA/CD1", isDirectory: true)
        let dirB = root.appendingPathComponent("AlbumB/CD1", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)

        let docsDir = root.appendingPathComponent("Documents", isDirectory: true)
        let manager = LinkedFoldersManager(
            storeURL: root.appendingPathComponent("linked.json"),
            documentsDir: docsDir
        )
        manager.link(dirA)

        let entry = LinkedEntry(relativePath: "01 Faixa.flac", name: "01 Faixa.flac", isFolder: false, size: nil, isCloudOnly: false)
        let legacyFile = docsDir
            .appendingPathComponent("iCloud", isDirectory: true)
            .appendingPathComponent("CD1", isDirectory: true)
            .appendingPathComponent("01 Faixa.flac")
        try fm.createDirectory(at: legacyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio-legado".utf8).write(to: legacyFile)

        // Com nome único, reconhece o arquivo já importado no caminho legado.
        XCTAssertTrue(manager.isImported(entry, in: manager.folders[0]))

        // Ao vincular outra pasta com o mesmo nome, o caminho legado fica ambíguo e não conta mais.
        manager.link(dirB)
        XCTAssertFalse(manager.isImported(entry, in: manager.folders[0]))
        XCTAssertFalse(manager.isImported(entry, in: manager.folders[1]))

        // Quando importado no caminho isolado por ID, só aquela pasta marca como importada.
        let scopedA = manager.destination(for: entry, in: manager.folders[0])
        try fm.createDirectory(at: scopedA.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio-novo".utf8).write(to: scopedA)
        XCTAssertTrue(manager.isImported(entry, in: manager.folders[0]))
        XCTAssertFalse(manager.isImported(entry, in: manager.folders[1]))
    }

    func testCoordinatedCopyReplacesExistingFileAtomicallyAndPreservesOnFailure() throws {
        let fm = FileManager.default
        let root = try makeTempDirectory()
        defer { try? fm.removeItem(at: root) }

        let source = root.appendingPathComponent("source.flac")
        let destDir = root.appendingPathComponent("dest", isDirectory: true)
        let dest = destDir.appendingPathComponent("track.flac")
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: dest)
        try Data("atualizado".utf8).write(to: source)

        // Falha durante a substituição: o arquivo original precisa continuar intacto e sem ".part" sobrando.
        enum ReplaceFailure: Error { case simulated }
        var destExistedDuringReplace = false
        XCTAssertThrowsError(
            try LinkedFoldersManager.coordinatedCopy(from: source, to: dest) { destURL, tempURL in
                destExistedDuringReplace = fm.fileExists(atPath: destURL.path)
                XCTAssertTrue(fm.fileExists(atPath: tempURL.path))
                throw ReplaceFailure.simulated
            }
        )
        XCTAssertTrue(destExistedDuringReplace)
        XCTAssertEqual(try Data(contentsOf: dest), Data("original".utf8))
        let leftoversAfterFailure = try fm.contentsOfDirectory(atPath: destDir.path).filter { $0.hasSuffix(".part") }
        XCTAssertTrue(leftoversAfterFailure.isEmpty)

        // Substituição real com sucesso sobrescreve o conteúdo sem deixar ".part".
        try LinkedFoldersManager.coordinatedCopy(from: source, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data("atualizado".utf8))
        let leftoversAfterSuccess = try fm.contentsOfDirectory(atPath: destDir.path).filter { $0.hasSuffix(".part") }
        XCTAssertTrue(leftoversAfterSuccess.isEmpty)
    }

    // MARK: - OfflineManager Downloads

    @MainActor
    private func makeTestOfflineManager(
        delay: TimeInterval,
        tokenCounter: (@MainActor () -> Void)? = nil
    ) -> (manager: OfflineManager, auth: GoogleAuthService, drive: GoogleDriveService, cleanup: @MainActor () -> Void) {
        MockDownloadURLProtocol.reset(delay: delay)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OctoOfflineTests-\(UUID().uuidString)", isDirectory: true)
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("AppSupport", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDownloadURLProtocol.self]

        let manager = OfflineManager(
            sessionConfiguration: config,
            documentsDir: docs,
            appSupportDir: support,
            scanOnInit: false,
            accessTokenProvider: {
                tokenCounter?()
                return "test-access-token"
            }
        )
        let auth = GoogleAuthService()
        let drive = GoogleDriveService(auth: auth)
        let cleanup: @MainActor () -> Void = {
            manager.flushIndex()
            try? FileManager.default.removeItem(at: root)
        }
        return (manager, auth, drive, cleanup)
    }

    @MainActor
    func testDownloadIncrementsLibraryRevisionOncePerTrack() async {
        let env = makeTestOfflineManager(delay: 0.01)
        defer { env.cleanup() }

        let startRevision = env.manager.libraryRevision
        let trackB = DriveItem(id: "rev-b", name: "Beta.flac", mimeType: "audio/flac", size: 4, folderName: "Album")
        let trackA = DriveItem(id: "rev-a", name: "Alpha.flac", mimeType: "audio/flac", size: 4, folderName: "Album")

        await env.manager.download(item: trackB, auth: env.auth, drive: env.drive)
        XCTAssertEqual(env.manager.downloadedTracks.count, 1)
        XCTAssertEqual(env.manager.libraryRevision, startRevision + 1)

        await env.manager.download(item: trackA, auth: env.auth, drive: env.drive)
        XCTAssertEqual(env.manager.downloadedTracks.count, 2)
        XCTAssertEqual(env.manager.libraryRevision, startRevision + 2)
        XCTAssertEqual(env.manager.downloadedTracks.map(\.id), ["rev-a", "rev-b"])
    }

    @MainActor
    func testDownloadAllRunsWithBoundedConcurrencyAndSpeedup() async {
        let perTrackDelay: TimeInterval = 0.15
        var tokenCalls = 0
        let env = makeTestOfflineManager(delay: perTrackDelay) {
            tokenCalls += 1
        }
        defer { env.cleanup() }

        // Baixa uma faixa antes para confirmar que itens já baixados são ignorados.
        let existing = DriveItem(id: "existing-0", name: "00 Existing.flac", mimeType: "audio/flac", size: 4, folderName: "Folder")
        await env.manager.download(item: existing, auth: env.auth, drive: env.drive)
        MockDownloadURLProtocol.reset(delay: perTrackDelay)
        tokenCalls = 0

        let folder = DriveItem(id: "folder-1", name: "Subpasta", mimeType: "application/vnd.google-apps.folder", size: nil, folderName: "Folder")
        let pendingTracks = (1...6).map { index in
            DriveItem(id: "track-\(index)", name: "0\(index) Track \(index).flac", mimeType: "audio/flac", size: 4, folderName: "Folder")
        }
        let allItems = [folder, existing] + pendingTracks

        let startRevision = env.manager.libraryRevision
        let startTime = CFAbsoluteTimeGetCurrent()
        await env.manager.downloadAll(allItems, auth: env.auth, drive: env.drive)
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime

        let stats = MockDownloadURLProtocol.snapshot()
        // 6 faixas novas + 1 existente = 7; pasta foi ignorada.
        XCTAssertEqual(env.manager.downloadedTracks.count, 7)
        // Cada uma das 6 faixas novas dispara exatamente 1 rebuild.
        XCTAssertEqual(env.manager.libraryRevision, startRevision + 6)
        // Concorrência limitada a 3 (e realmente paralela, > 1).
        XCTAssertEqual(stats.startedCount, 6)
        XCTAssertGreaterThanOrEqual(stats.maxConcurrent, 2)
        XCTAssertLessThanOrEqual(stats.maxConcurrent, OfflineManager.maxConcurrentFolderDownloads)
        // Execução em série levaria >= 6 * 0.15s = 0.90s; com limite 3, cai para ~0.30s.
        let serialFloor = Double(pendingTracks.count) * perTrackDelay
        XCTAssertLessThan(elapsed, serialFloor * 0.85, "Esperava ganho de tempo sobre execução em série (\(serialFloor)s), levou \(elapsed)s")
        // 1 aquecimento de token antes do TaskGroup + 1 leitura em cache por faixa.
        XCTAssertEqual(tokenCalls, 1 + pendingTracks.count)
    }

    @MainActor
    func testDownloadAllStopsEnqueueingWhenCancelled() async {
        let env = makeTestOfflineManager(delay: 0.2)
        defer { env.cleanup() }

        let tracks = (1...6).map { index in
            DriveItem(id: "cancel-\(index)", name: "0\(index) Cancel \(index).flac", mimeType: "audio/flac", size: 4, folderName: "CancelFolder")
        }

        let task = Task { @MainActor in
            await env.manager.downloadAll(tracks, auth: env.auth, drive: env.drive)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        await task.value

        let stats = MockDownloadURLProtocol.snapshot()
        XCTAssertLessThanOrEqual(stats.startedCount, OfflineManager.maxConcurrentFolderDownloads)
    }

    // MARK: - ChannelStageView

    /// Implementação de referência anterior (com dicionários locais por chamada) para validar
    /// paridade exata de coordenadas e medir o ganho do benchmark.
    private static func baselineUnitOffset(
        for label: String,
        index: Int,
        count: Int,
        hasFrontCenters: Bool = false
    ) -> CGPoint {
        let key = label.uppercased()
        if key == "LFE" || key == "LFE2" {
            return CGPoint(x: 0, y: 0.58)
        }
        let heights: [String: Double] = [
            "LTF": -40, "RTF": 40, "CTF": 0, "LTB": -140, "RTB": 140, "CTB": 180, "TS": 0,
            "LTM": -90, "RTM": 90
        ]
        if let a = heights[key] {
            let rad = a * .pi / 180
            let r = key == "TS" ? 0.0 : 0.55
            return CGPoint(x: r * sin(rad), y: -r * cos(rad))
        }
        let angles: [String: Double] = [
            "C": 0, "L": -45, "R": 45, "LC": -25, "RC": 25,
            "LS": -105, "RS": 105,
            "RLS": -150, "RRS": 150, "LRS": -150, "LB": -150, "RB": 150,
            "CS": 180, "LW": -70, "RW": 70, "LSD": -105, "RSD": 105, "M": 0
        ]
        let spreadFront: [String: Double] = ["L": -58, "R": 58, "LC": -29, "RC": 29]
        let degrees: Double
        if hasFrontCenters, let a = spreadFront[key] {
            degrees = a
        } else if let a = angles[key] {
            degrees = a
        } else {
            degrees = Double(index) / Double(max(count, 1)) * 360.0
        }
        let rad = degrees * .pi / 180
        return CGPoint(x: sin(rad), y: -cos(rad))
    }

    private static func baselineNodeKeys(_ labels: [String]) -> [(idx: Int, label: String, key: String)] {
        var counts: [String: Int] = [:]
        for l in labels { counts[l, default: 0] += 1 }
        return labels.enumerated().map { i, l in
            (i, l, (counts[l] ?? 0) > 1 ? "\(l)#\(i)" : l)
        }
    }

    @MainActor
    func testChannelStageUnitOffsetMatchesReferenceCoordinates() {
        let lfeLabels = ["LFE", "LFE2", "lfe", "Lfe2"]
        let heightLabels = ["LTF", "RTF", "CTF", "LTB", "RTB", "CTB", "TS", "LTM", "RTM", "Ltf", "Rtb", "ts"]
        let bedLabels = [
            "C", "L", "R", "LC", "RC", "LS", "RS",
            "RLS", "RRS", "LRS", "LB", "RB",
            "CS", "LW", "RW", "LSD", "RSD", "M",
            "Lc", "Rc", "Ls", "Rs", "Rls", "Rrs"
        ]
        let fallbackLabels = ["Aux1", "Ch9", "Outro", ""]

        let allLabels = lfeLabels + heightLabels + bedLabels + fallbackLabels
        for hasFrontCenters in [false, true] {
            for (index, label) in allLabels.enumerated() {
                let expected = Self.baselineUnitOffset(
                    for: label,
                    index: index,
                    count: allLabels.count,
                    hasFrontCenters: hasFrontCenters
                )
                let actual = ChannelStageView.unitOffset(
                    for: label,
                    index: index,
                    count: allLabels.count,
                    hasFrontCenters: hasFrontCenters
                )
                XCTAssertEqual(
                    actual.x,
                    expected.x,
                    accuracy: 1e-12,
                    "X divergente para \(label) (hasFrontCenters=\(hasFrontCenters))"
                )
                XCTAssertEqual(
                    actual.y,
                    expected.y,
                    accuracy: 1e-12,
                    "Y divergente para \(label) (hasFrontCenters=\(hasFrontCenters))"
                )
            }
        }

        // Fallback com count == 0 usa max(count, 1) sem divisão por zero.
        let zeroCountExpected = Self.baselineUnitOffset(for: "Unknown", index: 1, count: 0, hasFrontCenters: false)
        let zeroCountActual = ChannelStageView.unitOffset(for: "Unknown", index: 1, count: 0, hasFrontCenters: false)
        XCTAssertEqual(zeroCountActual.x, zeroCountExpected.x, accuracy: 1e-12)
        XCTAssertEqual(zeroCountActual.y, zeroCountExpected.y, accuracy: 1e-12)

        // Rótulos duplicados mantêm chaves únicas e coordenadas coerentes por índice.
        let duplicateLabels = ["L", "R", "Aux", "Aux", "L"]
        let keys = ChannelStageView.nodeKeys(duplicateLabels)
        XCTAssertEqual(keys.map(\.key), ["L#0", "R", "Aux#2", "Aux#3", "L#4"])
        for entry in keys {
            let expected = Self.baselineUnitOffset(for: entry.label, index: entry.idx, count: duplicateLabels.count)
            let actual = ChannelStageView.unitOffset(for: entry.label, index: entry.idx, count: duplicateLabels.count)
            XCTAssertEqual(actual.x, expected.x, accuracy: 1e-12)
            XCTAssertEqual(actual.y, expected.y, accuracy: 1e-12)
        }
    }

    @MainActor
    func testChannelStagePrecomputedLayoutsMatchNodeKeysAndUnitOffset() {
        let cases: [[String]] = [
            ["L", "R", "C", "LFE", "Ls", "Rs"],
            ["L", "R", "C", "LFE", "Rls", "Rrs", "Ls", "Rs"],
            Surround714Pair.channelLabels,
            ["L", "Lc", "C", "Rc", "R", "LFE", "Ls", "Rs"],
            ["L", "R", "Aux", "Aux", "LFE2"]
        ]

        for labels in cases {
            let expectedKeys = ChannelStageView.nodeKeys(labels)
            let hasFrontCenters = labels.contains { label in
                let upper = label.uppercased()
                return upper == "LC" || upper == "RC"
            }
            let layouts = ChannelStageView.nodeLayouts(for: labels)

            XCTAssertEqual(layouts.count, labels.count)
            for (layout, keyEntry) in zip(layouts, expectedKeys) {
                XCTAssertEqual(layout.idx, keyEntry.idx)
                XCTAssertEqual(layout.label, keyEntry.label)
                XCTAssertEqual(layout.key, keyEntry.key)
                XCTAssertEqual(layout.id, keyEntry.key)
                XCTAssertEqual(layout.isLFE, keyEntry.label.uppercased() == "LFE")

                let expectedOffset = ChannelStageView.unitOffset(
                    for: keyEntry.label,
                    index: keyEntry.idx,
                    count: labels.count,
                    hasFrontCenters: hasFrontCenters
                )
                XCTAssertEqual(layout.unitOffset.x, expectedOffset.x, accuracy: 1e-12)
                XCTAssertEqual(layout.unitOffset.y, expectedOffset.y, accuracy: 1e-12)
            }
        }
    }

    @MainActor
    func testChannelStageLayoutEvaluationBenchmarkSpeedup() {
        let labels = Surround714Pair.channelLabels
        let iterations = 10_000

        // Aquecimento para evitar ruído de inicialização na primeira medição.
        for _ in 0..<200 {
            _ = ChannelStageView.nodeLayouts(for: labels)
        }

        var baselineChecksum: CGFloat = 0
        let baselineStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let hasFrontCenters = labels.contains { ["LC", "RC"].contains($0.uppercased()) }
            for (idx, label, _) in Self.baselineNodeKeys(labels) {
                let pt = Self.baselineUnitOffset(
                    for: label,
                    index: idx,
                    count: labels.count,
                    hasFrontCenters: hasFrontCenters
                )
                baselineChecksum += pt.x + pt.y
            }
        }
        let baselineElapsed = CFAbsoluteTimeGetCurrent() - baselineStart

        var refactoredChecksum: CGFloat = 0
        let refactoredStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            for layout in ChannelStageView.nodeLayouts(for: labels) {
                refactoredChecksum += layout.unitOffset.x + layout.unitOffset.y
            }
        }
        let refactoredElapsed = CFAbsoluteTimeGetCurrent() - refactoredStart

        XCTAssertEqual(refactoredChecksum, baselineChecksum, accuracy: 1e-6)
        XCTAssertLessThan(
            refactoredElapsed,
            baselineElapsed,
            "Esperava ganho de tempo no layout sem dicionários (refatorado=\(refactoredElapsed)s, baseline=\(baselineElapsed)s)"
        )
    }

    @MainActor
    func testLiveChannelStageInstantiatesAndHandlesMeterUpdates() {
        let meter = ChannelMeter()

        // Configuração 5.1 (NowPlayingView) e 7.1.4 (Surround714View).
        let stage51 = LiveChannelStage(
            meter: meter,
            labels: ["L", "R", "C", "LFE", "Ls", "Rs"],
            muted: [3],
            isPlaying: true,
            onTap: { _ in },
            onLongPress: { _ in }
        )
        let stage714 = LiveChannelStage(
            meter: meter,
            labels: Surround714Pair.channelLabels,
            muted: [0, 8],
            isPlaying: true,
            onTap: { _ in },
            onLongPress: { _ in }
        )
        let staticStage = ChannelStageView(
            labels: Surround714Pair.channelLabels,
            muted: [],
            isPlaying: false,
            levels: Array(repeating: 0.25, count: 12),
            onTap: { _ in },
            onLongPress: { _ in }
        )

        let host51 = UIHostingController(rootView: stage51)
        host51.view.frame = CGRect(x: 0, y: 0, width: 320, height: 320)
        host51.view.layoutIfNeeded()

        let host714 = UIHostingController(rootView: stage714)
        host714.view.frame = CGRect(x: 0, y: 0, width: 320, height: 320)
        host714.view.layoutIfNeeded()

        let hostStatic = UIHostingController(rootView: staticStage)
        hostStatic.view.frame = CGRect(x: 0, y: 0, width: 320, height: 320)
        hostStatic.view.layoutIfNeeded()

        meter.update(Array(repeating: 0.6, count: 12))
        XCTAssertEqual(meter.levels.count, 12)
        meter.update(Array(repeating: 0.9, count: 12))
        XCTAssertEqual(meter.levels.first ?? 0, 0.9, accuracy: 0.001)
    }
}

private final class MockDownloadURLProtocol: URLProtocol {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var delay: TimeInterval = 0.05
        var inFlight = 0
        var maxConcurrent = 0
        var startedCount = 0
    }

    private static let state = State()
    private let workLock = NSLock()
    private var workItem: DispatchWorkItem?
    private var finished = false

    static func reset(delay: TimeInterval) {
        state.lock.lock()
        state.delay = delay
        state.inFlight = 0
        state.maxConcurrent = 0
        state.startedCount = 0
        state.lock.unlock()
    }

    static func snapshot() -> (maxConcurrent: Int, startedCount: Int) {
        state.lock.lock()
        defer { state.lock.unlock() }
        return (state.maxConcurrent, state.startedCount)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.lock.lock()
        Self.state.inFlight += 1
        Self.state.startedCount += 1
        if Self.state.inFlight > Self.state.maxConcurrent {
            Self.state.maxConcurrent = Self.state.inFlight
        }
        let delay = Self.state.delay
        Self.state.lock.unlock()

        let url = request.url ?? URL(string: "https://example.com")!
        let payload = Data([0x00, 0x01, 0x02, 0x03])

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.markFinishedIfNeeded() else { return }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: payload)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        workLock.lock()
        workItem = item
        workLock.unlock()

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay, execute: item)
    }

    override func stopLoading() {
        workLock.lock()
        let item = workItem
        workItem = nil
        workLock.unlock()
        item?.cancel()
        _ = markFinishedIfNeeded()
    }

    private func markFinishedIfNeeded() -> Bool {
        workLock.lock()
        if finished {
            workLock.unlock()
            return false
        }
        finished = true
        workItem = nil
        workLock.unlock()

        Self.state.lock.lock()
        Self.state.inFlight = max(0, Self.state.inFlight - 1)
        Self.state.lock.unlock()
        return true
    }
}
