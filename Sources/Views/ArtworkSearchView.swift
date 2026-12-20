import SwiftUI

/// "Buscar capa na internet": grade com as capas encontradas no iTunes e no Deezer.
/// Tocar numa capa baixa em tamanho grande e devolve para a edição (só grava ao Salvar).
struct ArtworkSearchView: View {
    let initialQuery: String
    let onPick: (UIImage) -> Void

    private struct SearchRequest: Equatable {
        var term: String
        var revision: Int = 0
    }

    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var searchRequest: SearchRequest
    @State private var results: [ArtworkSearch.Result] = []
    @State private var isSearching = false
    @State private var errorText: String?
    @State private var selectedResult: ArtworkSearch.Result?
    /// Falha ao baixar uma capa: aviso acima da grade, sem esconder as outras capas.
    @State private var downloadError: String?

    init(initialQuery: String, onPick: @escaping (UIImage) -> Void) {
        self.initialQuery = initialQuery
        self.onPick = onPick
        _query = State(initialValue: initialQuery)
        _searchRequest = State(initialValue: SearchRequest(term: initialQuery))
    }

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if isSearching && results.isEmpty {
                    ProgressView()
                        .padding(.top, 60)
                } else if let errorText {
                    ContentUnavailableView("Não foi possível buscar", systemImage: "wifi.exclamationmark", description: Text(errorText))
                        .padding(.top, 40)
                } else if results.isEmpty {
                    ContentUnavailableView(
                        "Nenhuma capa encontrada",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Tente só o nome do álbum, ou o artista e o álbum.")
                    )
                    .padding(.top, 40)
                } else {
                    if let downloadError {
                        Label(downloadError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                    }
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(results) { result in
                            Button {
                                selectedResult = result
                            } label: {
                                cell(result)
                            }
                            .buttonStyle(.plain)
                            .disabled(selectedResult != nil)
                        }
                    }
                    .padding(16)

                    Text("Capas do catálogo da Apple (iTunes) e do Deezer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 24)
                }
            }
            .navigationTitle("Capa na internet")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artista e álbum")
            .onSubmit(of: .search) {
                searchRequest = SearchRequest(term: query, revision: searchRequest.revision + 1)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        dismiss()
                    }
                }
            }
            .task(id: searchRequest) {
                let term = searchRequest.term
                isSearching = true
                errorText = nil
                downloadError = nil
                do {
                    let found = try await ArtworkSearch.search(term)
                    guard !Task.isCancelled else { return }
                    results = found
                    isSearching = false
                } catch {
                    guard !Task.isCancelled else { return }
                    results = []
                    errorText = error.localizedDescription
                    isSearching = false
                }
            }
            .task(id: selectedResult?.id) {
                guard let result = selectedResult else { return }
                downloadError = nil
                defer {
                    if selectedResult?.id == result.id {
                        selectedResult = nil
                    }
                }
                do {
                    let image = try await ArtworkSearch.download(result)
                    // Fechou a folha enquanto baixava: não troca a capa.
                    guard !Task.isCancelled else { return }
                    onPick(image)
                    dismiss()
                } catch {
                    guard !Task.isCancelled else { return }
                    downloadError = "Não foi possível baixar essa capa. Tente outra."
                }
            }
        }
    }

    private func cell(_ result: ArtworkSearch.Result) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            AsyncImage(url: result.thumbURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .failure:
                    Image(systemName: "photo").foregroundStyle(.secondary)
                default:
                    Color(.tertiarySystemFill)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if selectedResult?.id == result.id {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(0.35))
                    ProgressView().tint(.white)
                }
            }

            Text(result.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Text("\(result.artist) · \(result.source)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
