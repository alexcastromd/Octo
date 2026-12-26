import SwiftUI

/// O que vai ser apagado, à espera do código.
struct DeleteRequest: Identifiable {
    let id = UUID()
    let copies: [DuplicateCopy]
    /// "Apagar todas as músicas": também cancela os downloads em andamento.
    var isEverything = false

    var bytes: Int64 { copies.reduce(0) { $0 + $1.bytes } }
    /// Quantas o app não sabe se estão no Drive: apagando, podem não ter de onde voltar.
    var withoutDriveCopy: Int {
        copies.filter { copy in !copy.files.allSatisfy(LibraryExport.isOnDrive) }.count
    }
}

/// "Buscar e apagar": todos os arquivos do iPhone, com busca, para marcar vários e apagar juntos.
struct LibraryCleanupView: View {
    @Environment(OfflineManager.self) private var offline
    @State private var entries: [DuplicateCopy] = []
    @State private var visible: [DuplicateCopy] = []
    /// Continua marcado ao mudar a busca: dá para juntar resultados de buscas diferentes.
    @State private var selection: Set<String> = []
    @State private var query = ""
    @State private var request: DeleteRequest?
    @AppStorage("library.cleanupSort") private var sort: LibraryCleanup.Sort = .title

    private var selected: [DuplicateCopy] { entries.filter { selection.contains($0.id) } }

    private func refreshVisible() {
        visible = LibraryCleanup.sorted(LibraryCleanup.search(entries, query: query), by: sort)
    }

    var body: some View {
        let allSelected = !visible.isEmpty && visible.allSatisfy { selection.contains($0.id) }
        List {
            if !visible.isEmpty {
                Section {
                    ForEach(visible) { row($0) }
                } header: {
                    HStack {
                        Text(visible.count == 1 ? "1 música" : "\(visible.count) músicas")
                        Spacer()
                        Button(allSelected ? "Desmarcar todas" : "Marcar todas") {
                            if allSelected {
                                selection.subtract(visible.map(\.id))
                            } else {
                                selection.formUnion(visible.map(\.id))
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if visible.isEmpty {
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if offline.downloadedTracks.isEmpty {
                    ContentUnavailableView("Nenhuma música no iPhone", systemImage: "music.note")
                }
            }
        }
        .navigationTitle("Buscar e apagar")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Música, artista, álbum, pasta ou formato"
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Ordenar por", selection: $sort) {
                        ForEach(LibraryCleanup.Sort.allCases) { Text($0.label).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Ordenar")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty { deleteBar }
        }
        .deleteWithCode($request)
        .onChange(of: offline.libraryRevision, initial: true) { _, _ in
            entries = LibraryCleanup.entries(tracks: offline.downloadedTracks, pairs: offline.surroundPairs)
            selection.formIntersection(entries.map(\.id))
            refreshVisible()
        }
        .onChange(of: query) { _, _ in refreshVisible() }
        .onChange(of: sort) { _, _ in refreshVisible() }
    }

    private var deleteBar: some View {
        let chosen = selected
        let size = ByteCountFormatter.string(fromByteCount: chosen.reduce(0) { $0 + $1.bytes }, countStyle: .file)
        return HStack(spacing: 12) {
            DeleteCopiesButton(copies: chosen, request: $request) {
                Label("Apagar \(chosen.count) · \(size)", systemImage: "trash")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.red)

            // As marcadas podem estar fora da busca atual: este botão desmarca todas.
            Button {
                selection.removeAll()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 24, height: 38)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("Limpar seleção")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func row(_ copy: DuplicateCopy) -> some View {
        let isOn = selection.contains(copy.id)
        return Button {
            if isOn { selection.remove(copy.id) } else { selection.insert(copy.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                ArtworkView(filename: copy.main.artworkFilename, size: .thumb, cornerRadius: 6)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(copy.title)
                        .lineLimit(1)
                    Text("\(copy.artist) · \(copy.album)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    // O nome do arquivo separa cópias com o mesmo título ("Música (1).flac").
                    Text(copy.main.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(copy.formatLabel)
                    if copy.bytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: copy.bytes, countStyle: .file))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Mostra o que vai ser apagado e só libera o botão com o código certo. Na primeira vez, cria o código.
private struct DeleteCodeSheet: View {
    let request: DeleteRequest
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DeleteCode.storageKey) private var savedCode = ""
    @State private var typed = ""
    @FocusState private var isFocused: Bool

    private var isCreating: Bool { !DeleteCode.isComplete(savedCode) }
    private var isWrong: Bool {
        !isCreating && DeleteCode.isComplete(typed) && !DeleteCode.matches(typed, saved: savedCode)
    }

    private var warning: String {
        let base = "Os arquivos saem do iPhone e não dá para desfazer. No Drive nada muda."
        let n = request.withoutDriveCopy
        guard n > 0 else { return base }
        return base + "\n\nAtenção: " + Plural.count(n, "música não tem cópia conhecida no Drive.", "músicas não têm cópia conhecida no Drive.")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField(isCreating ? "Novo código" : "Código", text: $typed)
                        .keyboardType(.numberPad)
                        .font(.title2.monospacedDigit())
                        .multilineTextAlignment(.center)
                        .focused($isFocused)
                        .onChange(of: typed) { _, value in
                            let cleaned = DeleteCode.clean(value)
                            if cleaned != value { typed = cleaned }
                        }
                    if isCreating {
                        Button("Salvar código") {
                            savedCode = typed
                            typed = ""
                        }
                        .frame(maxWidth: .infinity)
                        .disabled(!DeleteCode.isComplete(typed))
                    } else {
                        Button("Apagar do iPhone", role: .destructive) {
                            dismiss()
                            onConfirm()
                        }
                        .frame(maxWidth: .infinity)
                        .disabled(!DeleteCode.matches(typed, saved: savedCode))
                    }
                } header: {
                    Text(isCreating
                        ? "Crie um código de \(DeleteCode.length) números"
                        : "Digite o seu código para apagar")
                        .textCase(nil)
                } footer: {
                    if isWrong {
                        Text("Código errado. Nada foi apagado.").foregroundStyle(.red)
                    } else if isCreating {
                        Text("Ele será pedido sempre que você apagar várias músicas de uma vez, para nada sumir sem querer.")
                    } else {
                        Text(warning)
                    }
                }

                Section {
                    ForEach(request.copies) { copy in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(copy.title).font(.subheadline).lineLimit(1)
                            Text("\(copy.artist) · \(copy.formatLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } header: {
                    Text("Vão ser apagadas · \(ByteCountFormatter.string(fromByteCount: request.bytes, countStyle: .file))")
                        .textCase(nil)
                }

                if !isCreating {
                    Section {
                        Button("Esqueci ou quero trocar o código") {
                            savedCode = ""
                            typed = ""
                            isFocused = true
                        }
                        .font(.footnote)
                    }
                }
            }
            .navigationTitle(request.copies.count == 1 ? "Apagar 1 música" : "Apagar \(request.copies.count) músicas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
            .onAppear { isFocused = true }
        }
    }
}

private struct DeleteWithCodeModifier: ViewModifier {
    @Environment(OfflineManager.self) private var offline
    @Environment(Surround714Player.self) private var surround714
    @Environment(StemsPlayer.self) private var stems
    @Binding var request: DeleteRequest?
    let onDeleted: () -> Void

    func body(content: Content) -> some View {
        content.sheet(item: $request) { pending in
            DeleteCodeSheet(request: pending) {
                if pending.isEverything {
                    // Os players leem os arquivos aos poucos: param antes de eles sumirem.
                    surround714.forgetAll()
                    stems.forgetAll()
                    offline.deleteAll()
                } else {
                    offline.deleteCopies(pending.copies, surround714: surround714, stems: stems)
                }
                onDeleted()
            }
        }
    }
}

/// Botão de apagar com a regra do app inteiro: uma música pede só confirmação; várias pedem o código
/// (a tela precisa ter `deleteWithCode`).
struct DeleteCopiesButton<Label: View>: View {
    @Environment(OfflineManager.self) private var offline
    @Environment(Surround714Player.self) private var surround714
    @Environment(StemsPlayer.self) private var stems
    @State private var confirming = false
    let copies: [DuplicateCopy]
    @Binding var request: DeleteRequest?
    @ViewBuilder let label: () -> Label

    init(copies: [DuplicateCopy], request: Binding<DeleteRequest?>, @ViewBuilder label: @escaping () -> Label) {
        self.copies = copies
        _request = request
        self.label = label
    }

    var body: some View {
        Button {
            if copies.count > 1 {
                request = DeleteRequest(copies: copies)
            } else {
                confirming = true
            }
        } label: {
            label()
        }
        .confirmDelete("Apagar “\(copies.first?.title ?? "")” do iPhone?", isPresented: $confirming) {
            offline.deleteCopies(copies, surround714: surround714, stems: stems)
        }
    }
}

extension View {
    /// Pede o código e só então apaga do iPhone o que está em `request`.
    func deleteWithCode(_ request: Binding<DeleteRequest?>, onDeleted: @escaping () -> Void = {}) -> some View {
        modifier(DeleteWithCodeModifier(request: request, onDeleted: onDeleted))
    }
}
