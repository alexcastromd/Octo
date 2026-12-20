import XCTest

/// Captura screenshots das telas principais do Octo no Simulador (rodado pelo GitHub Actions).
@MainActor
final class ScreenshotsUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testCaptureMainScreens() {
        let app = XCUIApplication()
        app.launch()

        // Aguarda a interface inicial assentar.
        sleep(2)
        capture("01-biblioteca")

        tapTab("Fontes", in: app)
        capture("02-fontes")

        tapTab("Estúdio", in: app)
        capture("03-estudio")

        tapTab("Ajustes", in: app)
        capture("04-ajustes")

        tapTab("Buscar", in: app)
        capture("05-buscar")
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

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()

        // 1. Anexa no .xcresult (padrão do Xcode).
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        // 2. Salva também como PNG direto em /tmp/octo-screenshots (no Simulador,
        //    o runner enxerga o /tmp do host macOS, facilitando o upload no CI).
        let dir = URL(fileURLWithPath: "/tmp/octo-screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(name).png")
        try? screenshot.pngRepresentation.write(to: fileURL)
    }
}
