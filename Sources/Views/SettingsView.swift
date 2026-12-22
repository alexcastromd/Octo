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
    @AppStorage(AlbumPageBackdrop.edgeCoverKey) private var edgeCover = false

    var body: some View {
        @Bindable var player = player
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
            }

            Section {
                Toggle(isOn: $softPlayerBackground) {
                    SettingsRow(title: "Fundo do player mais leve", icon: "circle.lefthalf.filled", color: .purple)
                }
            } footer: {
                Text("Mantém as cores da capa desfocada, com menos preto por cima.")
            }

            Section {
                Toggle(isOn: $edgeCover) {
                    SettingsRow(title: "Capa do álbum até a borda", icon: "photo.fill", color: .blue)
                }
            } footer: {
                Text("A capa ocupa a largura da tela e a cor dela cobre a página do álbum. Desligado, a lista de músicas fica com fundo branco (preto no modo escuro).")
            }

            // MARK: Som
            Section {
                Toggle(isOn: $player.gaplessEnabled) {
                    SettingsRow(title: "Sem pausa entre faixas", icon: "arrow.right.to.line", color: .indigo)
                }
                Toggle(isOn: $player.keepMixerBetweenTracks) {
                    SettingsRow(title: "Manter mixer entre faixas", icon: "slider.vertical.3", color: .orange)
                }
                Toggle(isOn: $player.soloMakeupEnabled) {
                    SettingsRow(title: "Compensar canal isolado", icon: "speaker.wave.3.fill", color: .red)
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
            } footer: {
                Text("Sem pausa: a próxima música emenda direto, sem silêncio (álbuns ao vivo, discos contínuos). Vale para músicas no iPhone, com o mixer sem edição.\n\nCanal isolado: quando só um canal fica tocando, aumenta 6 dB com limitador suave para não distorcer.")
            }

            // MARK: Biblioteca
            Section("Biblioteca") {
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
    @Environment(Surround714Player.self) private var surround714
    @Environment(StemsPlayer.self) private var stems
    @State private var confirmClearOffline = false

    var body: some View {
        List {
            Section {
                LabeledContent("Faixas", value: "\(offline.downloadedTracks.count)")
                LabeledContent("Álbuns", value: "\(offline.albums.count)")
                LabeledContent("Espaço usado", value: offline.formattedTotalStorage)
            }

            if !offline.downloadedTracks.isEmpty {
                Section {
                    Button("Apagar todas as músicas locais", role: .destructive) {
                        confirmClearOffline = true
                    }
                } footer: {
                    Text("Remove os arquivos do iPhone. O que está no Google Drive continua lá.")
                }
            }
        }
        .navigationTitle("Armazenamento")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Apagar todas as músicas locais?",
            isPresented: $confirmClearOffline,
            titleVisibility: .visible
        ) {
            Button("Apagar tudo", role: .destructive) {
                // O player 7.1.4 lê os dois arquivos aos poucos: para antes de apagá-los.
                surround714.forgetAll()
                stems.forgetAll()
                offline.deleteAll()
            }
            Button("Cancelar", role: .cancel) {}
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
