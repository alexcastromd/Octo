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

    // MARK: - Começar a tocar

    /// Toca `track` dentro de `list`. Com o aleatório ligado, a escolhida vem primeiro e o
    /// resto é embaralhado; sem ele, segue a ordem da lista a partir dela.
    mutating func start(_ track: DriveItem, in list: [DriveItem]) {
        let audioItems = list.filter { !$0.isFolder }
        original = audioItems.isEmpty ? [track] : audioItems
        if isShuffled {
            items = [track] + original.filter { $0.id != track.id }.shuffled()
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
            let rest = items.filter { $0.id != current.id }.shuffled()
            items = [current] + rest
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
        removeFromUpcoming(track.id, currentID: currentID)
        items.append(track)
        original.append(track)
    }

    /// Tira a faixa só do que ainda vai tocar (depois da atual), nas duas ordens.
    /// O que já tocou fica.
    mutating func removeFromUpcoming(_ id: String, currentID: String?) {
        if currentIndex + 1 < items.count {
            let head = items[...currentIndex]
            let tail = items[(currentIndex + 1)...].filter { $0.id != id }
            items = Array(head) + tail
        }
        if let currentID, let idx = original.firstIndex(where: { $0.id == currentID }) {
            let head = original[...idx]
            let tail = original[(idx + 1)...].filter { $0.id != id }
            original = Array(head) + tail
        } else {
            original.removeAll { $0.id == id }
        }
    }

    /// Remove itens de "A seguir" (offsets relativos a `upNext`).
    mutating func removeUpNext(atOffsets offsets: IndexSet, currentID: String?) {
        let absolute = offsets.map { currentIndex + 1 + $0 }.filter { items.indices.contains($0) }
        let removedIDs = Set(absolute.map { items[$0].id })
        for idx in absolute.sorted(by: >) {
            items.remove(at: idx)
        }
        original.removeAll { removedIDs.contains($0.id) && $0.id != currentID }
    }

    /// Reordena "A seguir" (offsets relativos a `upNext`).
    mutating func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard items.indices.contains(currentIndex) else { return }
        var upcoming = upNext
        upcoming.move(fromOffsets: source, toOffset: destination)
        items = Array(items[...currentIndex]) + upcoming
        // Sem aleatório, a ordem escolhida pelo usuário passa a ser a "original"
        // (senão ligar e desligar o aleatório desfazia a reordenação).
        if !isShuffled { original = items }
    }

    // MARK: - Faixas que mudaram ou sumiram

    /// Tira da fila as faixas que não passam em `keep`, nas duas ordens. Devolve se algo saiu.
    /// Não mexe em `currentIndex`: cada chamador decide o que fazer com a faixa atual.
    @discardableResult
    mutating func filter(keeping keep: (DriveItem) -> Bool) -> Bool {
        let newItems = items.filter(keep)
        let newOriginal = original.filter(keep)
        guard newItems.count != items.count || newOriginal.count != original.count else { return false }
        items = newItems
        original = newOriginal
        return true
    }

    /// Arquivos apagados do iPhone: os importados saem da fila (não há de onde tocar),
    /// exceto a faixa atual, que toca até o fim.
    mutating func removeDeleted(localImportIDs gone: Set<String>, currentID: String?) {
        guard !gone.isEmpty, !items.isEmpty else { return }
        let keep: (DriveItem) -> Bool = { !gone.contains($0.id) || $0.id == currentID }
        let newItems = items.filter(keep)
        guard newItems.count != items.count else { return }
        items = newItems
        original = original.filter(keep)
        currentIndex = items.firstIndex { $0.id == currentID } ?? min(currentIndex, max(items.count - 1, 0))
    }

    /// Faixas editadas na biblioteca (nome, álbum, capa): troca pelos dados novos.
    mutating func replaceTracks(_ byID: [String: DriveItem]) {
        items = items.map { byID[$0.id] ?? $0 }
        original = original.map { byID[$0.id] ?? $0 }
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
