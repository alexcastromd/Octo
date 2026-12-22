import XCTest

/// Captura screenshots e árvores de acessibilidade (`debugDescription`) das telas
/// principais do Octo no Simulador (rodado pelo GitHub Actions em `xcode-27`).
@MainActor
final class ScreenshotsUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    /// Captura as abas principais e o player em tela cheia (Capa e Palco) no modo claro.
    func testCaptureMainScreens() {
        let app = launchWithSampleTrack()

        // Aguarda a interface inicial assentar.
        sleep(2)
        capture("01-biblioteca", in: app)

        tapTab("Fontes", in: app)
        capture("02-fontes", in: app)

        tapTab("Estúdio", in: app)
        capture("03-estudio", in: app)

        captureSettings("04-ajustes", in: app)

        tapTab("Buscar", in: app)
        capture("05-buscar", in: app)

        // Volta para a Biblioteca para abrir o detalhe de um álbum e depois o mini player.
        tapTab("Biblioteca", in: app)
        let albumButton = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Horizonte Espacial")).firstMatch
        let albumLabel = app.staticTexts["Horizonte Espacial"].firstMatch
        if albumButton.waitForExistence(timeout: 3) {
            albumButton.tap()
            sleep(1)
            capture("06-album-detail", in: app)
            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            if backButton.waitForExistence(timeout: 3) {
                backButton.tap()
                sleep(1)
            }
        } else if albumLabel.waitForExistence(timeout: 2) {
            albumLabel.tap()
            sleep(1)
            capture("06-album-detail", in: app)
            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            if backButton.waitForExistence(timeout: 3) {
                backButton.tap()
                sleep(1)
            }
        }

        let miniTitle = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Teste Atmos")).firstMatch
        guard miniTitle.waitForExistence(timeout: 5) else {
            XCTFail("Mini player não apareceu com -uiTestSampleTrack")
            return
        }
        miniTitle.tap()

        let closeButton = app.buttons["Fechar"].firstMatch
        guard closeButton.waitForExistence(timeout: 5) else {
            XCTFail("Player não abriu a partir do mini player")
            return
        }
        sleep(1)
        capture("07-now-playing-capa", in: app)

        let palcoButton = app.buttons["Palco"].firstMatch
        if palcoButton.waitForExistence(timeout: 3) {
            palcoButton.tap()
            sleep(1)
            capture("08-now-playing-palco", in: app)
        }
    }

    /// Captura as abas adaptáveis no modo escuro (configurado via `simctl ui appearance dark`).
    func testCaptureDarkAdaptiveScreens() {
        let app = launchWithSampleTrack()

        sleep(2)
        capture("dark-01-biblioteca", in: app)

        tapTab("Fontes", in: app)
        capture("dark-02-fontes", in: app)

        tapTab("Estúdio", in: app)
        capture("dark-03-estudio", in: app)

        captureSettings("dark-04-ajustes", in: app)

        tapTab("Buscar", in: app)
        capture("dark-05-buscar", in: app)
    }

    private func launchWithSampleTrack() -> XCUIApplication {
        let app = XCUIApplication()
        // Usa faixa e biblioteca sintéticas em memória (sem dados pessoais nem acesso ao Drive).
        app.launchArguments = ["-uiTestSampleTrack", "-uiTestDemoLibrary"]
        app.launch()
        return app
    }

    /// Os Ajustes abrem pela engrenagem no topo da Biblioteca.
    private func captureSettings(_ name: String, in app: XCUIApplication) {
        tapTab("Biblioteca", in: app)
        let gear = app.buttons["Ajustes"].firstMatch
        guard gear.waitForExistence(timeout: 3) else {
            XCTFail("Botão Ajustes não encontrado na Biblioteca")
            return
        }
        gear.tap()
        sleep(1)
        capture(name, in: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
    }

    private func tapTab(_ label: String, in app: XCUIApplication) {
        // No iOS 26/27 a aba de busca (.search) fica separada da TabBar como botão.
        let tabButton = app.tabBars.buttons[label]
        if tabButton.waitForExistence(timeout: 3) {
            tabButton.tap()
        } else {
            let anyButton = app.buttons[label].firstMatch
            if anyButton.waitForExistence(timeout: 3) {
                anyButton.tap()
            }
        }
        sleep(1)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let screenshot = XCUIScreen.main.screenshot()
        let hierarchy = app.debugDescription

        // 1. Anexa PNG e hierarquia no .xcresult (padrão do Xcode).
        let imageAttachment = XCTAttachment(screenshot: screenshot)
        imageAttachment.name = name
        imageAttachment.lifetime = .keepAlways
        add(imageAttachment)

        let hierarchyAttachment = XCTAttachment(string: hierarchy)
        hierarchyAttachment.name = "\(name)-hierarchy"
        hierarchyAttachment.lifetime = .keepAlways
        add(hierarchyAttachment)

        // 2. Salva direto em /tmp/octo-screenshots (no Simulador, o runner enxerga o /tmp
        //    do host macOS, facilitando a geração do pacote de design no CI).
        let dir = URL(fileURLWithPath: "/tmp/octo-screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
        try? hierarchy.write(
            to: dir.appendingPathComponent("\(name).hierarchy.txt"),
            atomically: true,
            encoding: .utf8
        )
    }
}
