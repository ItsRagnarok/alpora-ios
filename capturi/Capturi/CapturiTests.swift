import StoreKitTest
import XCTest

/// Capturi pentru App Store Connect, cu abonamentele și prețurile din Alpora.storekit.
@MainActor
final class CapturiTests: XCTestCase {
    private var store: SKTestSession!

    override func setUp() async throws {
        continueAfterFailure = false
        store = try SKTestSession(configurationFileNamed: "Alpora")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.storefront = "ROU"
        store.locale = Locale(identifier: "ro_RO")
    }

    func testAbonament() {
        let app = open("-AlporaTab", "profile", "-AlporaPaywall", "YES")
        let yearly = app.buttons.matching(NSPredicate(format: "label CONTAINS 'anual' AND label CONTAINS '99,99'")).firstMatch
        let monthly = app.buttons.matching(NSPredicate(format: "label CONTAINS 'lunar' AND label CONTAINS '9,99' AND NOT label CONTAINS '99,99'")).firstMatch
        let loaded = yearly.waitForExistence(timeout: 90)
        save("abonament-sus")
        XCTAssertTrue(loaded, "Prețurile nu s-au încărcat")
        XCTAssertTrue(monthly.exists)

        app.swipeUp()
        sleep(2)
        yearly.tap()
        save("abonament-anual")
        monthly.tap()
        sleep(1)
        save("abonament-lunar")
    }

    func testEcrane() {
        for tab in ["routes", "map", "conditions", "community", "profile"] {
            let app = open("-AlporaTab", tab)
            sleep(30)
            save("ecran-\(tab)")
            app.terminate()
        }
    }

    private func open(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(ro)", "-AppleLocale", "ro_RO"]
        app.launch()
        return app
    }

    private func save(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
