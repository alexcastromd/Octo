import SwiftUI

/// Ajustes no jeito do app Ajustes do iOS: linhas curtas com ícone colorido e o que é
/// técnico (Client ID, diagnóstico, números do armazenamento) em telas próprias.
/// Aberto pela engrenagem no topo da Biblioteca (usa a navegação dela).
struct SettingsView: View {
    @Environment(GoogleAuthService.self) private var auth
    @Environment(OfflineManager.self) private var offline
    @Environment(AudioPlayerManager.self) private var player
    @AppStorage("appTheme") private var appThemeRaw: String = AppTheme.system.rawValue
    @AppStorage("libraryShowFileNames") private var showFileNames = false
    @AppStorage(ArtworkBlurBackground.softKey) private var softPlayerBackground = false
    @AppStorage(LivingBackgroundMode.key) private var livingBackgroundRaw = LivingBackgroundMode.off.rawValue
    @AppStorage(AlbumPageBackdrop.edgeCoverKey) private var edgeCover = false

    var body: some View {
        @Bindable var player = player
        @Bindable var offline = offline
        List {
            // MARK: Aparência
            Section {
                Picker("Aparência", selection: $appThemeRaw) {
                    Text("Automático").tag(AppTheme.system.rawValue)
                    Text("Claro").tag(AppTheme.light.rawValue)
                    Text("Escuro").tag(AppTheme.dark.rawValue)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } header: {
                Text("Aparência")
            }

            Section {
                Toggle(isOn: $softPlayerBackground) {
                    SettingsRow(title: "Fundo do player mais leve", icon: "circle.lefthalf.filled", color: .purple,
                                detail: "Cores da capa com menos preto por cima.")
                }
                Picker(selection: $livingBackgroundRaw) {
                    ForEach(LivingBackgroundMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                } label: {
                    SettingsRow(title: "Fundo que respira", icon: "waveform", color: .pink,
                                detail: "Luzes com as cores da capa se movem com a música. Gasta um pouco mais de bateria.")
                }
                .pickerStyle(.menu)
                Toggle(isOn: $edgeCover) {
                    SettingsRow(title: "Capa do álbum até a borda", icon: "photo.fill", color: .blue,
                                detail: "Ocupa a largura da tela, e a cor dela cobre a página do álbum.")
                }
            }

            // MARK: Som
            Section {
                Toggle(isOn: $player.gaplessEnabled) {
                    SettingsRow(title: "Sem pausa entre faixas", icon: "arrow.right.to.line", color: .indigo,
                                detail: "Emenda a próxima música sem silêncio. Só no iPhone e com o mixer sem edição.")
                }
                Toggle(isOn: $player.keepMixerBetweenTracks) {
                    SettingsRow(title: "Manter mixer entre faixas", icon: "slider.vertical.3", color: .orange,
                                detail: "Canais mudos e volumes continuam na próxima música.")
                }
                Toggle(isOn: $player.soloMakeupEnabled) {
                    SettingsRow(title: "Compensar canal isolado", icon: "speaker.wave.3.fill", color: .red,
                                detail: "Aumenta 6 dB quando só um canal toca, sem distorcer.")
                }
                NavigationLink {
                    AudioDiagnosticsView()
                } label: {
                    SettingsRow(
                        title: "Diagnóstico de áudio",
                        icon: "waveform.path.ecg",
                        color: .teal,
                        value: player.streamInfo.outputPortName.isEmpty ? nil : player.streamInfo.outputPortName
                    )
                }
            } header: {
                Text("Som")
            }

            // MARK: Biblioteca
            Section {
                Toggle(isOn: $offline.separateAtmos) {
                    SettingsRow(title: "Separar álbuns Atmos", icon: "square.split.2x1.fill", color: .indigo,
                                detail: "Álbum com Atmos e outros formatos aparece como dois. Para mudar só um, use o menu … dele.")
                }
                Toggle(isOn: $showFileNames) {
                    SettingsRow(title: "Mostrar nome dos arquivos", icon: "doc.text.fill", color: .gray)
                }
                NavigationLink {
                    LibraryOrganizerView()
                } label: {
                    SettingsRow(title: "Organizar biblioteca", icon: "square.stack.3d.down.right.fill", color: .purple)
                }
                NavigationLink {
                    HiddenTracksView()
                } label: {
                    SettingsRow(
                        title: "Músicas ocultas",
                        icon: "eye.slash.fill",
                        color: .gray,
                        value: offline.hiddenTrackIDs.isEmpty ? nil : "\(offline.hiddenTrackIDs.count)"
                    )
                }
                NavigationLink {
                    StorageSettingsView()
                } label: {
                    SettingsRow(title: "Armazenamento", icon: "internaldrive.fill", color: .green, value: offline.formattedTotalStorage)
                }
                NavigationLink {
                    LibraryExportView()
                } label: {
                    SettingsRow(title: "Exportar informações", icon: "square.and.arrow.up.fill", color: .blue)
                }
            } header: {
                Text("Biblioteca")
            }

            // MARK: Fontes
            Section("Fontes") {
                NavigationLink {
                    GoogleDriveSettingsView()
                } label: {
                    SettingsRow(
                        title: "Google Drive",
                        icon: "externaldrive.fill.badge.icloud",
                        color: .blue,
                        value: auth.isSignedIn ? "Conectado" : "Desconectado"
                    )
                }
                NavigationLink {
                    WiFiUploadSheet()
                } label: {
                    SettingsRow(title: "Enviar do computador", icon: "laptopcomputer.and.iphone", color: .cyan)
                }
            }

            // MARK: Sobre
            Section {
                LabeledContent("Versão", value: Self.versionText)
            }
        }
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }
}

// MARK: - Google Drive

private struct GoogleDriveSettingsView: View {
    @Environment(GoogleAuthService.self) private var auth

    var body: some View {
        @Bindable var auth = auth
        List {
            Section {
                if auth.isSignedIn {
                    Label("Conectado", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                } else {
                    Button {
                        Task { await auth.signIn() }
                    } label: {
                        HStack {
                            Text("Entrar com Google")
                            if auth.isAuthenticating {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(auth.clientId.isEmpty || auth.isAuthenticating)
                }

                if let err = auth.errorMessage {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                TextField("123456-xxxx.apps.googleusercontent.com", text: $auth.clientId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
            } header: {
                Text("OAuth Client ID (iOS)")
            } footer: {
                Text("Só precisa mudar se você criou outro projeto no Google Cloud.")
            }

            if auth.isSignedIn {
                Section {
                    Button("Sair da conta Google", role: .destructive) {
                        auth.signOut()
                    }
                }
            }
        }
        .navigationTitle("Google Drive")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Armazenamento

private struct StorageSettingsView: View {
    @Environment(OfflineManager.self) private var offline
    @State private var request: DeleteRequest?

    var body: some View {
        List {
            Section {
                LabeledContent("Músicas", value: "\(offline.songCount)")
                LabeledContent("Álbuns", value: "\(offline.albums.count)")
                LabeledContent("Espaço usado", value: offline.formattedTotalStorage)
            }

            if !offline.downloadedTracks.isEmpty {
                Section {
                    Button("Apagar todas as músicas locais", role: .destructive) {
                        request = DeleteRequest(
                            copies: LibraryCleanup.entries(tracks: offline.downloadedTracks, pairs: offline.surroundPairs),
                            isEverything: true
                        )
                    }
                } footer: {
                    Text(Self.deleteAllWarning(offline))
                }
            }
        }
        .navigationTitle("Armazenamento")
        .navigationBarTitleDisplayMode(.inline)
        .deleteWithCode($request)
    }

    /// Só promete que continua no Drive o que o app sabe que está lá.
    private static func deleteAllWarning(_ offline: OfflineManager) -> String {
        let base = "Pede o seu código. O que está no Google Drive continua lá."
        let missing = DeleteRequest(
            copies: LibraryCleanup.entries(tracks: offline.downloadedTracks, pairs: offline.surroundPairs)
        ).withoutDriveCopy
        guard missing > 0 else { return base }
        return base + " " + Plural.count(missing, "música não tem cópia conhecida no Drive.", "músicas não têm cópia conhecida no Drive.")
    }
}

// MARK: - Exportar informações

private struct LibraryExportView: View {
    @Environment(OfflineManager.self) private var offline
    private struct Files: Sendable {
        let json: URL
        let csv: URL
        let summary: LibraryExport.Summary
    }

    @State private var files: Files?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                if let summary = files?.summary {
                    LabeledContent("Baixadas do Google Drive", value: "\(summary.fromDrive)")
                    LabeledContent("Importadas no iPhone", value: "\(summary.imported)")
                    LabeledContent("Só no Drive", value: "\(summary.onlyInDrive)")
                }
            } footer: {
                Text("\"Só no Drive\" usa a última lista da tela Músicas do Drive. Se ela nunca foi aberta, essas músicas não entram.")
            }

            Section {
                if let files {
                    ShareLink(item: files.json) {
                        Label("Para agentes de IA (JSON)", systemImage: "sparkles")
                    }
                    ShareLink(item: files.csv) {
                        Label("Planilha (CSV)", systemImage: "tablecells")
                    }
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else {
                    HStack {
                        Text("Preparando…")
                        Spacer()
                        ProgressView()
                    }
                }
            } footer: {
                Text("Os dois têm as mesmas informações; a planilha abre no Numbers e no Excel. Para cada arquivo de música: origem, título, artista, álbum, formato, canais, duração, tamanho, pasta, data e o que foi editado ou ocultado no app. As músicas não vão junto.")
            }
        }
        .navigationTitle("Exportar informações")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: offline.libraryRevision) { await prepare() }
    }

    private func prepare() async {
        files = nil
        errorMessage = nil
        let tracks = offline.downloadedTracks
        let hidden = offline.hiddenTrackIDs
        let albumArtists = Dictionary(tracks.map { ($0.id, offline.albumArtist(for: $0)) }, uniquingKeysWith: { a, _ in a })
        var versions: [String: String] = [:]
        for group in offline.versionGroups {
            for track in group.tracks { versions[track.id] = group.title }
        }
        let versionNames = versions
        // Ler a lista do Drive e montar o texto fora da thread da tela.
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Files, Error> in
            Result {
                let export = LibraryExport(
                    tracks: tracks, driveFolders: DriveSongsCache.loadLast(),
                    hiddenIDs: hidden, albumArtists: albumArtists, versionNames: versionNames
                )
                let folder = FileManager.default.temporaryDirectory
                return Files(json: try export.writeJSON(to: folder), csv: try export.write(to: folder), summary: export.summary)
            }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let ready):
            files = ready
        case .failure(let error):
            errorMessage = "Não foi possível criar os arquivos: \(error.localizedDescription)"
        }
    }
}

// MARK: - Diagnóstico

private struct AudioDiagnosticsView: View {
    @Environment(AudioPlayerManager.self) private var player

    var body: some View {
        let info = player.streamInfo
        List {
            Section {
                LabeledContent("Saída atual", value: info.outputPortName.isEmpty ? "—" : info.outputPortName)
                LabeledContent("Canais ativos", value: "\(info.outputChannels) ch")
                LabeledContent("Máximo da saída", value: "\(info.maxOutputChannels) ch")
                LabeledContent("Multicanal", value: info.supportsMultichannel ? "Habilitado" : "Desabilitado")
                LabeledContent("Áudio Espacial (iOS)", value: info.isSpatialAudioEnabled ? "Ativo" : "Inativo")
            } footer: {
                Text("Lido da sessão de áudio do iOS (AVAudioSession).")
            }

            Section {
                Button("Atualizar leitura") {
                    player.configureAudioSession()
                }
            }
        }
        .navigationTitle("Diagnóstico de áudio")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { player.refreshRouteInfo() }
    }
}
