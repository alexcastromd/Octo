import XCTest

/// Testes de performance e fluidez dos gestos principais (abrir do mini player,
/// swipe para baixo para minimizar, alternar Capa/Palco e Espacial/Estéreo).
///
/// Observação: no Simulador do GitHub Actions (CPU/GPU virtualizadas), use os números
/// como linha de base comparativa entre commits — para FPS real a 60/120 Hz, rode no
/// iPhone físico via Instruments (Animation Hitches).
@MainActor
final class PerformanceUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testOpenAndSwipeDownToMinimizePerformance() {
        let app = launchWithSampleTrack()
        let miniTitle = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Teste Atmos")).firstMatch
        XCTAssertTrue(miniTitle.waitForExistence(timeout: 5), "Mini player não apareceu com -uiTestSampleTrack")

        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()], options: options) {
            miniTitle.tap()
            let closeButton = app.buttons["Fechar"].firstMatch
            XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Player não abriu a partir do mini player")

            // Swipe para baixo a partir do terço superior (gesto nativo da transição de zoom).
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.90))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.02)

            XCTAssertTrue(closeButton.waitForNonExistence(timeout: 4), "Swipe para baixo não minimizou o player")
            XCTAssertTrue(miniTitle.waitForExistence(timeout: 3), "Mini player não reapareceu após minimizar")
        }
    }

    func testPanelAndSpatialTogglePerformance() {
        let app = launchWithSampleTrack()
        let miniTitle = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Teste Atmos")).firstMatch
        XCTAssertTrue(miniTitle.waitForExistence(timeout: 5))
        miniTitle.tap()

        let closeButton = app.buttons["Fechar"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))

        let palcoButton = app.buttons["Palco"].firstMatch
        let capaButton = app.buttons["Capa"].firstMatch
        let estereoButton = app.buttons["Estéreo"].firstMatch
        let espacialButton = app.buttons["Espacial"].firstMatch
        XCTAssertTrue(palcoButton.waitForExistence(timeout: 3))
        XCTAssertTrue(estereoButton.waitForExistence(timeout: 3))

        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()], options: options) {
            palcoButton.tap()
            capaButton.tap()
            estereoButton.tap()
            espacialButton.tap()
        }
    }

    private func launchWithSampleTrack() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestSampleTrack"]
        app.launch()
        return app
    }
}
