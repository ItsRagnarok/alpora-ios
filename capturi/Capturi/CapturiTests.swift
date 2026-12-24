import CoreLocation
import StoreKitTest
import XCTest

/// Capturi pentru App Store Connect, cu abonamentele și prețurile din Alpora.storekit.
@MainActor
final class CapturiTests: XCTestCase {
    private var store: SKTestSession!

    override func setUp() async throws {
        continueAfterFailure = true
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

    func testPostari() {
        for (form, name) in [("postari", "ecran-postari"), ("postare-noua", "ecran-postare-noua")] {
            let app = open("-AlporaTab", "community", "-AlporaForm", form)
            sleep(12)
            save(name)
            app.terminate()
        }
    }

    func testAdmin() {
        let app = open("-AlporaTab", "profile", "-AlporaForm", "admin")
        sleep(12)
        save("ecran-admin")
        app.swipeUp()
        sleep(2)
        save("ecran-admin-2")
    }

    /// Pozele pentru pagina din App Store: un traseu real, cu poziția simulată la Lacul Bucura.
    func testMagazinTraseu() {
        simulateLocation(45.3595, 22.8745)
        let app = open("-AlporaTab", "routes")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        sleep(8)
        search.tap()
        search.typeText("Lacul Bucura - V\n")
        sleep(12)
        save("magazin-trasee")
        let route = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Lacul Bucura - Vârful Peleaga'")).firstMatch
        for _ in 0..<8 where !(route.exists && route.isHittable) { app.swipeUp() }
        route.tap()
        sleep(15)
        save("magazin-detaliu")
        app.swipeUp()
        sleep(10)
        save("magazin-harta-profil")
        app.swipeUp()
        sleep(3)
        save("magazin-harta-profil-2")
        let start = app.buttons["Pornește traseul"]
        for _ in 0..<5 where !(start.exists && start.isHittable) { app.swipeDown() }
        start.tap()
        sleep(8)
        allowLocation()
        sleep(12)
        save("magazin-gps")
    }

    /// Înregistrarea unei ture: telefonul „merge” pe traseu cu `simctl location start`, pornit din flux.
    func testInregistrareA() { record("a", "-ProbaMers", "YES") }
    func testInregistrareB() { record("b", "-ProbaFaraSemnificative", "YES") }

    private func record(_ name: String, _ extra: String...) {
        let app = XCUIApplication()
        app.launchArguments = ["-AlporaTab", "routes", "-AppleLanguages", "(ro)", "-AppleLocale", "ro_RO"] + extra
        app.launch()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        sleep(6)
        search.tap()
        search.typeText("Lacul Bucura - V\n")
        let route = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Lacul Bucura - Vârful Peleaga'")).firstMatch
        XCTAssertTrue(route.waitForExistence(timeout: 20))
        route.tap()
        let start = app.buttons["Pornește traseul"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        sleep(4)
        start.tap()
        let recordButton = app.buttons["Pornește înregistrarea"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 10))
        // Întâi doar ecranul deschis: vin poziții noi fără înregistrare?
        sleep(3)
        recordButton.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 6) { allow.tap() }
        sleep(45)
        save("magazin-inregistrare-\(name)")
        let labels = app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label)
        print("INREGISTRARE", name, labels)
        app.terminate()
        XCTAssertFalse(labels.contains("0 m, Distanță"), "Distanța nu a crescut")
    }

    func testMagazinSOS() {
        simulateLocation(45.3595, 22.8745)
        let app = open("-AlporaTab", "map")
        sleep(12)
        app.buttons["Urgență"].firstMatch.tap()
        sleep(4)
        let allow = app.buttons["Permite accesul la locație"]
        if allow.exists { allow.tap() }
        sleep(3)
        allowLocation()
        sleep(12)
        save("magazin-sos")
        app.swipeUp()
        sleep(3)
        save("magazin-sos-2")
    }

    func testMagazinConditii() {
        let app = open("-AlporaTab", "conditions")
        sleep(15)
        save("magazin-conditii")
        app.staticTexts["Munții Bucegi"].firstMatch.tap()
        sleep(8)
        save("magazin-masiv")
    }

    private func simulateLocation(_ latitude: Double, _ longitude: Double) {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: 2041, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
    }

    private func allowLocation() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow While Using App", "Permite când aplicația este utilizată", "Allow Once"] where board.buttons[label].exists {
            board.buttons[label].tap()
            return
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
