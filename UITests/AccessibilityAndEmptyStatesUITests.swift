import XCTest

/// Verifica rótulos de VoiceOver nos controles de reprodução e estados vazios da busca.
@MainActor
final class AccessibilityAndEmptyStatesUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPlaybackControlsVoiceOverLabelsAndScrubBar() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestSampleTrack"]
        app.launch()

        // Mini player deve expor botão nativo para abrir o player e rótulos nos controles.
        let miniOpenButton = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Teste Atmos")).firstMatch
        XCTAssertTrue(miniOpenButton.waitForExistence(timeout: 5), "Botão do mini player não encontrado")
        XCTAssertTrue(app.buttons["Reproduzir"].firstMatch.waitForExistence(timeout: 3), "Rótulo Reproduzir ausente no mini player")
        XCTAssertTrue(app.buttons["Próxima faixa"].firstMatch.waitForExistence(timeout: 3), "Rótulo Próxima faixa ausente no mini player")

        miniOpenButton.tap()

        XCTAssertTrue(app.buttons["Fechar"].firstMatch.waitForExistence(timeout: 5), "NowPlayingView não abriu")
        XCTAssertTrue(app.buttons["Faixa anterior"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Reproduzir"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Próxima faixa"].firstMatch.exists)

        let scrubBar = app.descendants(matching: .any)["Posição da reprodução"].firstMatch
        XCTAssertTrue(scrubBar.waitForExistence(timeout: 3), "SleekScrubBar sem rótulo de acessibilidade")
        if let value = scrubBar.value as? String {
            XCTAssertTrue(value.contains("3:30"), "Valor do scrub bar inesperado: \(value)")
        } else {
            XCTFail("Valor de acessibilidade do SleekScrubBar ausente")
        }
    }

    func testLibrarySearchEmptyStateOverlay() {
        let app = XCUIApplication()
        app.launch()

        tapTab("Buscar", in: app)

        let emptyPrompt = app.staticTexts["Buscar na biblioteca"].firstMatch
        XCTAssertTrue(emptyPrompt.waitForExistence(timeout: 5), "Estado vazio inicial da busca não apareceu")

        let searchField = app.searchFields.firstMatch
        if searchField.waitForExistence(timeout: 3) {
            searchField.tap()
            searchField.typeText("zzzz-sem-resultado")
            XCTAssertTrue(emptyPrompt.waitForNonExistence(timeout: 3), "Estado inicial continuou visível durante a busca")
        }
    }

    private func tapTab(_ label: String, in app: XCUIApplication) {
        let tabButton = app.tabBars.buttons[label]
        if tabButton.waitForExistence(timeout: 3) {
            tabButton.tap()
        } else {
            let anyButton = app.buttons[label].firstMatch
            if anyButton.waitForExistence(timeout: 3) {
                anyButton.tap()
            }
        }
    }
}
