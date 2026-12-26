import Foundation

/// Fila de reprodução do player principal: a ordem que está tocando, a ordem original
/// (para desligar o aleatório), a faixa atual, aleatório e repetir.
///
/// É um `struct` sem AVFoundation, sem disco e sem `async`: só regras de fila. Antes essas
/// regras ficavam espalhadas pelo `AudioPlayerManager`; aqui dá para testar cada uma
/// isoladamente (ver `PlaybackQueueTests`).
///
/// Vários métodos recebem `currentID` (a faixa que o player mostra como atual) em vez de
/// usar `items[currentIndex]`: durante um carregamento os dois podem divergir por um instante,
/// e a regra antiga sempre se guiou pela faixa mostrada.
struct PlaybackQueue: Equatable {
    enum RepeatMode: CaseIterable {
        case off, all, one
    }

    /// Ordem que está tocando (embaralhada quando `isShuffled`).
    var items: [DriveItem] = []
    /// Ordem original da lista escolhida, usada ao desligar o aleatório.
    var original: [DriveItem] = []
    var currentIndex = 0
    var isShuffled = false
    var repeatMode: RepeatMode = .off

    var isEmpty: Bool { items.isEmpty }

    /// Faixas que vêm depois da atual.
    var upNext: [DriveItem] {
        guard currentIndex + 1 < items.count else { return [] }
        return Array(items[(currentIndex + 1)...])
    }

    /// Faixa que vem depois da atual (a mesma regra do "próxima"): com "repetir tudo",
    /// o fim da fila volta ao começo.
    var nextIndex: Int? {
        if currentIndex + 1 < items.count { return currentIndex + 1 }
        if repeatMode == .all, !items.isEmpty { return 0 }
        return nil
    }

    /// Faixa anterior para o botão "anterior" (nil = não há; o player volta ao 0:00).
    var previousIndex: Int? {
        if currentIndex > 0 { return currentIndex - 1 }
        if repeatMode == .all, !items.isEmpty { return items.count - 1 }
        return nil
    }

    /// Há outra faixa para pular quando a atual falha (não conta voltar para ela mesma).
    var hasNextForAutoSkip: Bool {
        currentIndex + 1 < items.count || (repeatMode == .all && items.count > 1)
    }

    /// Verdadeiro quando os dois arrays dividem exatamente o mesmo buffer em memória (O(1), sem comparar itens).
    static func hasSameStorage(_ a: [DriveItem], _ b: [DriveItem]) -> Bool {
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }
        return a.withUnsafeBufferPointer { $0.baseAddress } == b.withUnsafeBufferPointer { $0.baseAddress }
    }

    /// Remove ocorrências de `id` estritamente depois de `index` sem copiar o prefixo (nem o array se ausente).
    private static func remove(id: String, after index: Int, in array: inout [DriveItem]) {
        let start = index + 1
        guard start < array.count else { return }
        guard let firstHit = array[start...].firstIndex(where: { $0.id == id }) else { return }
        var write = firstHit
        var read = firstHit + 1
        while read < array.count {
            if array[read].id != id {
                array[write] = array[read]
                write += 1
            }
            read += 1
        }
        array.removeLast(array.count - write)
    }

    private func canMutateSharedOrder(currentID: String?) -> Bool {
        guard Self.hasSameStorage(items, original),
              let currentID,
              items.indices.contains(currentIndex),
              items[currentIndex].id == currentID else { return false }
        return !items[..<currentIndex].contains(where: { $0.id == currentID })
    }

    private static func replace(in array: inout [DriveItem], using byID: [String: DriveItem]) {
        guard let firstHit = array.firstIndex(where: { byID[$0.id] != nil }) else { return }
        for i in firstHit..<array.count {
            if let fresh = byID[array[i].id] {
                array[i] = fresh
            }
        }
    }

    // MARK: - Começar a tocar

    /// Toca `track` dentro de `list`. Com o aleatório ligado, a escolhida vem primeiro e o
    /// resto é embaralhado; sem ele, segue a ordem da lista a partir dela.
    mutating func start(_ track: DriveItem, in list: [DriveItem]) {
        let audioItems = list.contains(where: \.isFolder) ? list.filter { !$0.isFolder } : list
        original = audioItems.isEmpty ? [track] : audioItems
        if isShuffled {
            var shuffled: [DriveItem] = []
            shuffled.reserveCapacity(original.count)
            shuffled.append(track)
            for item in original where item.id != track.id {
                shuffled.append(item)
            }
            if shuffled.count > 2 {
                shuffled[1...].shuffle()
            }
            items = shuffled
            currentIndex = 0
        } else {
            items = original
            currentIndex = items.firstIndex(where: { $0.id == track.id }) ?? 0
        }
    }

    /// "Aleatório" do álbum: `order` já embaralhada (o player olha a primeira antes, para
    /// mandar pares 7.1.4 ao motor certo).
    mutating func startShuffled(original list: [DriveItem], order: [DriveItem]) {
        isShuffled = true
        original = list
        items = order
        currentIndex = 0
    }

    /// Volta a fila de uma sessão salva. Repetir não é salvo: fica como estava.
    mutating func restore(items: [DriveItem], original: [DriveItem], index: Int, isShuffled: Bool) {
        self.items = items
        self.original = original
        self.currentIndex = index
        self.isShuffled = isShuffled
    }

    // MARK: - Aleatório e repetir

    /// Liga/desliga o aleatório. Embaralha uma vez só (cada faixa toca uma vez)
    /// e, ao desligar, volta à ordem original a partir da faixa atual.
    mutating func toggleShuffle(current: DriveItem?) {
        isShuffled.toggle()
        guard let current, !items.isEmpty else { return }
        if isShuffled {
            var shuffled: [DriveItem] = []
            shuffled.reserveCapacity(items.count)
            shuffled.append(current)
            for item in items where item.id != current.id {
                shuffled.append(item)
            }
            if shuffled.count > 2 {
                shuffled[1...].shuffle()
            }
            items = shuffled
            currentIndex = 0
        } else {
            items = original.isEmpty ? items : original
            currentIndex = items.firstIndex(where: { $0.id == current.id }) ?? 0
        }
    }

    /// Desligado → repetir tudo → repetir uma → desligado (a ordem do app Música).
    mutating func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - Editar "A seguir"

    /// "Tocar a seguir": entra logo depois da atual nas duas ordens. Se já estava em
    /// "A seguir", muda de lugar em vez de tocar duas vezes; a atual não entra de novo.
    mutating func insertNext(_ track: DriveItem, currentID: String?) {
        guard track.id != currentID else { return }
        if canMutateSharedOrder(currentID: currentID) {
            // Solta a referência duplicada para permitir mutação in-place quando não houver outra cópia.
            original = []
            Self.remove(id: track.id, after: currentIndex, in: &items)
            items.insert(track, at: min(currentIndex + 1, items.count))
            original = items
            return
        }
        removeFromUpcoming(track.id, currentID: currentID)
        items.insert(track, at: min(currentIndex + 1, items.count))
        if let currentID, let idx = original.firstIndex(where: { $0.id == currentID }) {
            original.insert(track, at: idx + 1)
        } else {
            original.append(track)
        }
    }

    /// "Tocar por último": vai para o fim (se já estava em "A seguir", sai de onde estava).
    mutating func append(_ track: DriveItem, currentID: String?) {
        guard track.id != currentID else { return }
        if canMutateSharedOrder(currentID: currentID) {
            original = []
            Self.remove(id: track.id, after: currentIndex, in: &items)
            items.append(track)
            original = items
            return
        }
        removeFromUpcoming(track.id, currentID: currentID)
        items.append(track)
        original.append(track)
    }

    /// Tira a faixa só do que ainda vai tocar (depois da atual), nas duas ordens.
    /// O que já tocou fica.
    mutating func removeFromUpcoming(_ id: String, currentID: String?) {
        if canMutateSharedOrder(currentID: currentID) {
            guard currentIndex + 1 < items.count,
                  items[(currentIndex + 1)...].contains(where: { $0.id == id }) else { return }
            original = []
            Self.remove(id: id, after: currentIndex, in: &items)
            original = items
            return
        }
        Self.remove(id: id, after: currentIndex, in: &items)
        if let currentID, let idx = original.firstIndex(where: { $0.id == currentID }) {
            Self.remove(id: id, after: idx, in: &original)
        } else if original.contains(where: { $0.id == id }) {
            original.removeAll { $0.id == id }
        }
    }

    /// Remove itens de "A seguir" (offsets relativos a `upNext`).
    mutating func removeUpNext(atOffsets offsets: IndexSet, currentID: String?) {
        let base = currentIndex + 1
        guard base < items.count else { return }
        var toRemove = IndexSet()
        var removedIDs = Set<String>()
        for offset in offsets {
            let idx = base + offset
            guard items.indices.contains(idx) else { continue }
            toRemove.insert(idx)
            removedIDs.insert(items[idx].id)
        }
        guard !toRemove.isEmpty else { return }

        let removedCurrent = currentID.map(removedIDs.contains) ?? false
        let shareOriginal = !removedCurrent
            && Self.hasSameStorage(items, original)
            && !items.enumerated().contains { !toRemove.contains($0.offset) && removedIDs.contains($0.element.id) && $0.element.id != currentID }
        if shareOriginal {
            original = []
        }
        if let first = toRemove.first {
            var write = first
            for read in first..<items.count where !toRemove.contains(read) {
                if write != read { items[write] = items[read] }
                write += 1
            }
            items.removeLast(items.count - write)
        }
        if shareOriginal {
            original = items
        } else if original.contains(where: { removedIDs.contains($0.id) && $0.id != currentID }) {
            original.removeAll { removedIDs.contains($0.id) && $0.id != currentID }
        }
    }

    /// Reordena "A seguir" (offsets relativos a `upNext`).
    mutating func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard items.indices.contains(currentIndex) else { return }
        let base = currentIndex + 1
        guard base < items.count else { return }
        let upcomingCount = items.count - base
        var shifted = IndexSet()
        for offset in source where offset >= 0 && offset < upcomingCount {
            shifted.insert(base + offset)
        }
        guard !shifted.isEmpty else { return }
        let clampedDestination = base + min(max(destination, 0), upcomingCount)
        if !isShuffled && Self.hasSameStorage(items, original) {
            original = []
        }
        items.move(fromOffsets: shifted, toOffset: clampedDestination)
        // Sem aleatório, a ordem escolhida pelo usuário passa a ser a "original"
        // (senão ligar e desligar o aleatório desfazia a reordenação).
        if !isShuffled { original = items }
    }

    // MARK: - Faixas que mudaram ou sumiram

    /// Tira da fila as faixas que não passam em `keep`, nas duas ordens. Devolve se algo saiu.
    /// Não mexe em `currentIndex`: cada chamador decide o que fazer com a faixa atual.
    @discardableResult
    mutating func filter(keeping keep: (DriveItem) -> Bool) -> Bool {
        if Self.hasSameStorage(items, original) {
            guard items.contains(where: { !keep($0) }) else { return false }
            original = []
            items.removeAll { !keep($0) }
            original = items
            return true
        }
        var changed = false
        if items.contains(where: { !keep($0) }) {
            items.removeAll { !keep($0) }
            changed = true
        }
        if original.contains(where: { !keep($0) }) {
            original.removeAll { !keep($0) }
            changed = true
        }
        return changed
    }

    /// Arquivos apagados do iPhone: os importados saem da fila (não há de onde tocar),
    /// exceto a faixa atual, que toca até o fim.
    mutating func removeDeleted(localImportIDs gone: Set<String>, currentID: String?) {
        guard !gone.isEmpty, !items.isEmpty else { return }
        let shouldDrop: (DriveItem) -> Bool = { gone.contains($0.id) && $0.id != currentID }
        guard items.contains(where: shouldDrop) else { return }
        if Self.hasSameStorage(items, original) {
            original = []
            items.removeAll(where: shouldDrop)
            original = items
        } else {
            items.removeAll(where: shouldDrop)
            if original.contains(where: shouldDrop) {
                original.removeAll(where: shouldDrop)
            }
        }
        currentIndex = items.firstIndex { $0.id == currentID } ?? min(currentIndex, max(items.count - 1, 0))
    }

    /// Faixas editadas na biblioteca (nome, álbum, capa): troca pelos dados novos.
    mutating func replaceTracks(_ byID: [String: DriveItem]) {
        guard !byID.isEmpty else { return }
        if Self.hasSameStorage(items, original) {
            guard let firstHit = items.firstIndex(where: { byID[$0.id] != nil }) else { return }
            original = []
            for i in firstHit..<items.count {
                if let fresh = byID[items[i].id] {
                    items[i] = fresh
                }
            }
            original = items
        } else {
            Self.replace(in: &items, using: byID)
            Self.replace(in: &original, using: byID)
        }
    }

    // MARK: - Sessão salva

    /// Máximo de faixas guardadas na sessão.
    static let sessionLimit = 1000

    /// Trecho da fila que vale guardar: filas enormes (biblioteca inteira) guardam só
    /// 200 faixas antes e 800 depois da atual.
    var sessionWindow: Range<Int> {
        guard items.count > Self.sessionLimit else { return items.indices }
        return max(0, currentIndex - 200)..<min(items.count, currentIndex + 800)
    }

    /// O trecho já guardado ainda serve? Sim enquanto a atual está nele com folga para a frente:
    /// assim uma fila enorme é regravada a cada centenas de músicas, e não a cada troca.
    func sessionWindowStillFits(_ window: Range<Int>) -> Bool {
        window.contains(currentIndex)
            && (window.upperBound == items.count || window.upperBound - currentIndex >= 200)
    }
}
