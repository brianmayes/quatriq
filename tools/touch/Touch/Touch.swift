// SPDX-License-Identifier: AGPL-3.0-only
import XCTest

/// Real taps and drags on the app in the simulator. Run with tools/touch.sh, which installs Quatriq first.
final class Touch: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.brianmayes.quatriq")
    override func setUp() { continueAfterFailure = true }
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    private func open(_ more: [String] = []) { app.launchArguments = ["-sample", "YES"] + more; app.launch(); XCTAssert(app.buttons["Paint"].waitForExistence(timeout: 15)); sleep(2) }

    func testPaint() {
        open()
        app.buttons["Paint"].tap()
        XCTAssert(app.buttons["Done"].waitForExistence(timeout: 10)); sleep(1); shot("1 start")
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        // A part: the body goes blue.
        app.buttons["Toolhead 4, Blue"].tap()
        at(0.45, 0.33).tap(); sleep(1); shot("2 body")
        XCTAssert(app.buttons["Undo"].isEnabled)
        // A brush stroke across the body in orange, then one beside the model, which only turns it.
        app.buttons["Toolhead 3, Orange"].tap()
        app.buttons["Brush"].tap(); sleep(1)
        at(0.35, 0.30).press(forDuration: 0.05, thenDragTo: at(0.50, 0.33)); sleep(1); shot("3 stroke")
        at(0.10, 0.14).press(forDuration: 0.05, thenDragTo: at(0.40, 0.14)); sleep(1); shot("4 turned")
        app.buttons["Undo"].tap(); sleep(1); shot("5 undone")
        app.buttons["Undo"].tap(); sleep(1); shot("6 undone twice")
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        at(0.45, 0.33).tap(); sleep(1)
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Slice"].waitForExistence(timeout: 10)); sleep(1); shot("7 done")
        app.buttons["Slice"].tap()
        XCTAssert(app.buttons["Print"].waitForExistence(timeout: 90)); sleep(2); shot("8 sliced")
    }
    func testMove() {
        open()
        app.buttons["Move"].tap()
        XCTAssert(app.buttons["Auto-Rotate"].waitForExistence(timeout: 10)); sleep(1); shot("1 start")
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        // Upside down, then the way up Orca likes, then flat on a side I tap.
        app.buttons["Flip"].tap(); sleep(1); shot("2 flipped")
        XCTAssert(app.buttons["Undo"].isEnabled)
        app.buttons["Auto-Rotate"].tap(); sleep(6); shot("3 best")
        app.buttons["Lay Flat"].tap(); sleep(1)
        at(0.45, 0.30).tap(); sleep(1); shot("4 laid")
        while app.buttons["Undo"].isEnabled { app.buttons["Undo"].tap() }
        sleep(1); shot("5 undone")
        // Turn by a typed angle, and mirror.
        let angle = app.textFields["Angle"]; angle.tap(); sleep(1); angle.typeText("30"); shot("6 typing"); app.buttons["Set"].tap(); sleep(1)
        XCTAssertEqual(angle.value as? String, "30")
        app.buttons["Turn left"].tap(); app.buttons["Mirror"].tap(); sleep(1); app.buttons["Left to Right"].tap(); sleep(1); shot("7 turned")
        // Half the size, by typing.
        app.buttons["Size"].tap(); sleep(1); shot("8 size")
        let percent = app.textFields["Percent"]; percent.tap(); sleep(1); percent.typeText("50"); app.buttons["Set"].tap(); sleep(1); shot("9 half")
        XCTAssertEqual(percent.value as? String, "50")
        // Copies.
        app.buttons["Copies"].tap(); sleep(1)
        app.buttons["One more"].tap(); app.buttons["One more"].tap(); sleep(1); shot("a three")
        XCTAssertEqual(app.textFields["How many"].value as? String, "3")
        let fill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fill the Plate'")).firstMatch; fill.tap(); sleep(2); shot("b full")
        app.buttons["Undo"].tap(); sleep(1)
        app.buttons["Done"].tap(); XCTAssert(app.buttons["Slice"].waitForExistence(timeout: 10)); sleep(1); shot("c done")
        // Painting one paints them all.
        app.buttons["Paint"].tap(); XCTAssert(app.buttons["Done"].waitForExistence(timeout: 10)); sleep(1); shot("d paint")
        app.buttons["Cancel"].tap(); sleep(1)
        app.buttons["Slice"].tap(); XCTAssert(app.buttons["Print"].waitForExistence(timeout: 90)); sleep(2); shot("e sliced")
    }
    /// Several things in one file. THINGS is the file, passed on by touch.sh.
    func testMoveThings() throws {
        let file = try XCTUnwrap(ProcessInfo.processInfo.environment["THINGS"])
        app.launchArguments = ["-open", file]; app.launch(); XCTAssert(app.buttons["Move"].waitForExistence(timeout: 15)); sleep(2)
        app.buttons["Move"].tap(); XCTAssert(app.buttons["Auto-Rotate"].waitForExistence(timeout: 10)); sleep(1)
        let who = { (n: String) in self.app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", n)).firstMatch.exists }
        XCTAssert(who("All 3 things"))
        at(0.65, 0.29).tap(); sleep(1); shot("1 bracket"); XCTAssert(who("Bracket"))
        app.buttons["Lay Flat"].tap(); at(0.65, 0.29).tap(); sleep(1); shot("2 laid")
        XCTAssert(app.buttons["Undo"].isEnabled); XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '× 14 mm'")).firstMatch.exists)
        app.buttons["Copies"].tap(); app.buttons["One more"].tap(); app.buttons["One more"].tap(); sleep(1); shot("3 copies")
        at(0.20, 0.17).tap(); sleep(1); XCTAssert(who("All 3 things"))
        app.buttons["Done"].tap(); XCTAssert(app.buttons["Slice"].waitForExistence(timeout: 10)); sleep(1); shot("4 done")
        app.buttons["Slice"].tap(); XCTAssert(app.buttons["Print"].waitForExistence(timeout: 90)); sleep(2); shot("5 sliced")
    }
    /// The app is killed in the middle of painting, then of moving, and has to carry on. Then the demo printer, start to finish.
    func testZKeep() {
        open()
        app.buttons["Paint"].tap(); XCTAssert(app.buttons["Done"].waitForExistence(timeout: 10)); sleep(1)
        app.buttons["Toolhead 4, Blue"].tap(); at(0.45, 0.33).tap(); sleep(2); shot("1 painted")
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssert(app.buttons["Undo"].waitForExistence(timeout: 15)); sleep(2); shot("2 back")
        XCTAssert(app.buttons["Undo"].isEnabled)
        app.buttons["Done"].tap(); XCTAssert(app.buttons["Move"].waitForExistence(timeout: 10)); sleep(1)
        app.buttons["Move"].tap(); XCTAssert(app.buttons["Flip"].waitForExistence(timeout: 10)); sleep(1)
        app.buttons["Copies"].tap(); app.buttons["One more"].tap(); sleep(2); shot("3 two")
        app.terminate(); app.launch()
        XCTAssert(app.buttons["Undo"].waitForExistence(timeout: 15)); sleep(2); shot("4 back")
        app.buttons["Done"].tap(); XCTAssert(app.buttons["Slice"].waitForExistence(timeout: 10)); sleep(2)
        app.terminate(); app.launch(); XCTAssert(app.buttons["Slice"].waitForExistence(timeout: 15)); sleep(2); shot("5 kept")
        XCTAssert(app.staticTexts["2 copies"].exists)
        app.buttons["Slice"].tap(); let go = app.buttons["Print"]; XCTAssert(go.waitForExistence(timeout: 90)); go.tap()
        let demo = app.buttons["Try a Demo U1"]; sleep(1); while !demo.isHittable { app.swipeUp(velocity: .slow) }; shot("6 no printer"); demo.tap(); sleep(2); shot("7 demo")
        app.buttons["Done"].firstMatch.tap(); sleep(1); go.tap(); sleep(3); shot("8 before")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Raise the Plate'")).firstMatch.tap(); sleep(1); shot("8b ask"); app.buttons["Raise It"].firstMatch.tap(); sleep(1)
        XCTAssertFalse(app.buttons["Start Print"].isEnabled); sleep(4); shot("8c up")
        app.buttons["Start Print"].tap(); sleep(45); shot("9 printing")
        app.buttons["Pause"].tap(); XCTAssert(app.buttons["Resume"].waitForExistence(timeout: 8)); shot("a paused")
        app.buttons["Resume"].tap(); XCTAssert(app.buttons["Pause"].waitForExistence(timeout: 8))
        app.buttons["Stop"].tap(); app.buttons["Stop Print"].firstMatch.tap(); XCTAssert(app.staticTexts["Stopped"].waitForExistence(timeout: 8)); shot("b stopped")
    }
    func testSpool() {
        open()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Toolhead 1, Black'")).firstMatch.tap(); sleep(1); shot("a toolheads")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Black' AND label CONTAINS 'PETG'")).firstMatch.tap(); sleep(1); shot("b spool")
        app.buttons["Red"].firstMatch.tap(); sleep(1); shot("c red")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Material'")).firstMatch.tap(); sleep(1)
        app.buttons["TPU"].firstMatch.tap(); sleep(1); shot("d tpu")
        app.navigationBars["Toolhead 1"].buttons.firstMatch.tap(); sleep(1); shot("e back")
        app.buttons["Done"].firstMatch.tap(); sleep(1); shot("f plate")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Toolhead 1, Red'")).firstMatch.exists)
    }
    func testThemes() {
        open()
        app.buttons["More"].tap(); app.buttons["Themes"].tap(); sleep(3)
        for t in ["Studio", "Glass", "Gold Plate", "Blueprint", "Carbon", "Night Shift", "My Spools"] {
            let b = app.buttons[t]; XCTAssert(b.waitForExistence(timeout: 5)); b.tap(); sleep(1); XCTAssert(b.isSelected); shot("T \(t)")
        }
        app.buttons["Light"].tap(); sleep(2); shot("U light"); app.buttons["Dark"].tap(); sleep(2); shot("U dark")
        app.buttons["Toolhead 4, Blue"].tap(); sleep(2); shot("V blue")
        app.buttons["Automatic"].tap(); app.buttons["Done"].firstMatch.tap(); sleep(1); XCTAssert(app.buttons["Slice"].isHittable)
        app.terminate(); app.launch(); sleep(4); shot("W kept")
    }
    func testAdvanced() {
        open()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '0.20 mm Standard'")).firstMatch.tap(); sleep(1); shot("A simple")
        app.buttons["Advanced"].tap(); XCTAssert(app.buttons["Quality"].waitForExistence(timeout: 15)); sleep(1); shot("B advanced")
        app.buttons["Quality"].tap(); sleep(1); shot("C quality")
        let f = app.textFields["Outer wall"].firstMatch
        while !f.isHittable { app.swipeUp(velocity: .slow) }
        f.tap(); f.press(forDuration: 1.0); app.menuItems["Select All"].firstMatch.tap(); f.typeText("0.55\n"); sleep(1)
        app.buttons["Outer wall"].firstMatch.tap(); sleep(1); shot("D changed")
        app.navigationBars["Quality"].buttons.firstMatch.tap(); sleep(1); shot("E back")
        let find = app.textFields["Find a print setting"]; find.tap(); find.typeText("seam\n"); sleep(1); shot("F search")
        app.buttons["Clear"].tap(); sleep(1); app.swipeUp(); sleep(1); shot("F scrolled")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Black PETG'")).firstMatch.tap(); sleep(2); shot("G filament")
        app.buttons["Filament"].firstMatch.tap(); sleep(1); app.swipeUp(); sleep(1); shot("H temperatures")
    }
    /// Needs a real U1 on the network. It only connects and reads the spools.
    func testZFind() {
        open()
        app.buttons["More"].tap(); app.buttons["Your U1"].tap(); shot("m looking")
        let u1 = app.buttons.matching(NSPredicate(format: "label CONTAINS 'U1' AND label CONTAINS 'Connect'")).firstMatch
        XCTAssert(u1.waitForExistence(timeout: 15)); shot("n found")
        u1.tap(); sleep(4); shot("o connected")
        // Through the Pi that passes on to it, when AWAY names one.
        if let away = ProcessInfo.processInfo.environment["AWAY"] {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Away from home'")).firstMatch.tap(); sleep(1); shot("q away")
            app.buttons["Raspberry Pi"].tap(); sleep(1)
            let f = app.textFields["The computer's name in Tailscale"]
            while !f.isHittable { app.swipeUp(velocity: .slow) }
            f.tap(); f.typeText(away + "\n")
            XCTAssert(app.buttons["Remove"].waitForExistence(timeout: 15)); sleep(1); shot("r saved")
            app.navigationBars["Away from Home"].buttons.firstMatch.tap(); sleep(1)
            // Disconnect, connect again: the way in should still be there.
            while !app.buttons["Disconnect"].isHittable { app.swipeUp() }
            app.buttons["Disconnect"].tap(); XCTAssert(u1.waitForExistence(timeout: 15)); u1.tap(); sleep(4)
            XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Away from home' AND label CONTAINS 'Ready'")).firstMatch.exists); shot("s kept")
        }
        app.buttons["Done"].firstMatch.tap(); sleep(2); shot("p plate")
    }
}
