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

        // Ambele carduri trebuie să fie deasupra barei cu butonul de cumpărare.
        let bar = app.buttons["Autentifică-te ca să continui"]
        for _ in 0..<6 where monthly.frame.maxY > bar.frame.minY - 40 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
            sleep(3)
        }
        XCTAssertLessThan(monthly.frame.maxY, bar.frame.minY, "Prețul lunar e acoperit de bară")
        yearly.tap()
        sleep(1)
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
            if tab == "conditions" {
                let credit = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Sursa datelor meteo'")).firstMatch
                for _ in 0..<8 where !(credit.exists && credit.isHittable) { app.swipeUp() }
                sleep(2)
                save("ecran-conditions-sursa")
            }
            app.terminate()
        }
    }

    func testFormulare() {
        for form in ["stay", "guide", "expedition"] {
            let app = open("-AlporaTab", "community", "-AlporaForm", form)
            sleep(12)
            save("ecran-form-\(form)")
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
