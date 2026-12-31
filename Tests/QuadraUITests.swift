import XCTest
import UIKit

final class QuadraUITests: XCTestCase {
    /// The tests look for the Korean interface text, whatever language the device uses.
    private let korean=["-AppleLanguages","(ko)","-AppleLocale","ko_KR"]

    @MainActor func testPatternsSelectionPersistenceAndCapture() throws {
        let app=XCUIApplication()
        app.launchArguments=["--no-ads","--sample"]+korean
        app.launch()
        XCTAssertTrue(app.buttons["reset-controls"].waitForExistence(timeout: 15))
        app.buttons["reset-controls"].tap()
        let preview=app.descendants(matching: .any).matching(identifier: "camera-preview").firstMatch
        let frame=preview.frame
        let initialValue=dial(in: app).value as? String
        for pattern in ["crossLarge","diamond"] {
            let button=app.buttons["pattern-\(pattern)"]
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.minY,preview.frame.maxY)
            button.tap()
            waitSelected(button)
            XCTAssertEqual(dial(in: app).value as? String,initialValue)
            XCTAssertEqual(preview.frame,frame)
            sleep(1)
            let shot=XCTAttachment(screenshot: app.screenshot())
            shot.name="pattern-\(pattern)-preview"; shot.lifetime = .keepAlways; add(shot)
            app.buttons["shutter"].tap()
            if pattern=="crossLarge" { allowPhotos() }
            XCTAssertTrue(app.staticTexts["사진 앱에 저장했어요"].waitForExistence(timeout: 30))
        }
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["pattern-diamond"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["pattern-diamond"].isSelected,"Pattern selection was not restored")
        XCTAssertEqual(dial(in: app).value as? String,initialValue)
        app.buttons["compare"].tap()
        app.buttons["pattern-crossLarge"].tap()
        XCTAssertTrue(app.staticTexts["YURI"].exists)
        app.buttons["reset-controls"].tap()
        waitSelected(app.buttons["pattern-quadra"])
    }

    /// A consent check that never answers must not hold up the camera or the recent capture sheet.
    @MainActor func testSilentConsentCheckBlocksNothing() throws {
        let app=XCUIApplication()
        app.launchArguments=["--sample","--consent-reset","--consent-silent"]+korean
        app.launch()
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 15))
        app.buttons["shutter"].tap()
        let photos=XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@",["Allow","허용"])).firstMatch
        if photos.waitForExistence(timeout: 10) { photos.tap() } // only on a fresh install
        XCTAssertTrue(app.staticTexts["사진 앱에 저장했어요"].waitForExistence(timeout: 30))
        for _ in 0..<2 {
            app.buttons["recent-capture"].tap()
            XCTAssertTrue(app.navigationBars["최근 촬영"].waitForExistence(timeout: 5))
            app.buttons["닫기"].tap()
            sleep(11) // past the time limit: still no ad
        }
    }

    @MainActor func testVideo01RecordingAndPlayback() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the attached camera and microphone")
        #else
        let app=XCUIApplication()
        app.launchArguments=["--no-ads"]+korean
        let monitor=addUIInterruptionMonitor(withDescription: "Recording permissions") { alert in
            for title in ["Allow","OK","허용","확인","Allow Adding Photos","사진 추가 허용"] {
                if alert.buttons[title].exists { alert.buttons[title].tap(); return true }
            }
            return false
        }
        app.launch()
        XCTAssertTrue(app.buttons["mode-video"].waitForExistence(timeout: 15))
        app.buttons["mode-video"].tap()
        expectation(for: NSPredicate(format: "enabled == true"),evaluatedWith: app.buttons["shutter"])
        waitForExpectations(timeout: 20)
        app.buttons["shutter"].tap()
        sleep(1); app.tap()
        expectation(for: NSPredicate(format: "label == '녹화 종료'"),evaluatedWith: app.buttons["shutter"])
        waitForExpectations(timeout: 20)
        XCTAssertFalse(app.buttons["mode-photo"].isEnabled)
        XCTAssertFalse(app.buttons["전후면 카메라 전환"].isEnabled)
        app.buttons["pattern-crossLarge"].tap()
        waitSelected(app.buttons["pattern-crossLarge"])
        sleep(2)
        app.buttons["control-pitch"].tap()
        dragDial(in: app,toRight: false)
        app.buttons["pattern-diamond"].tap()
        XCTAssertTrue(app.buttons["pattern-diamond"].isSelected)
        sleep(2)
        let recording=XCTAttachment(screenshot: app.screenshot())
        recording.name="glass-video-recording"; recording.lifetime = .keepAlways; add(recording)
        app.buttons["shutter"].tap()
        XCTAssertTrue(app.staticTexts["동영상을 사진 앱에 저장했어요"].waitForExistence(timeout: 60))
        app.buttons["recent-capture"].tap()
        XCTAssertTrue(app.navigationBars["최근 촬영"].waitForExistence(timeout: 10))
        assertVideoVisible(in: app)
        let playback=XCTAttachment(screenshot: app.screenshot())
        playback.name="glass-video-playback"; playback.lifetime = .keepAlways; add(playback)
        app.buttons["닫기"].tap()
        app.buttons["recent-capture"].tap()
        assertVideoVisible(in: app)
        app.buttons["닫기"].tap()
        app.buttons["reset-controls"].tap()
        removeUIInterruptionMonitor(monitor)
        #endif
    }

    @MainActor func testVideo02FrontCameraBackgroundFinish() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the attached camera")
        #else
        let app=XCUIApplication()
        app.launchArguments=korean
        app.launch()
        XCTAssertTrue(app.buttons["mode-video"].waitForExistence(timeout: 15))
        app.buttons["mode-video"].tap()
        expectation(for: NSPredicate(format: "enabled == true"),evaluatedWith: app.buttons["shutter"])
        waitForExpectations(timeout: 20)
        app.buttons["전후면 카메라 전환"].tap()
        sleep(2)
        app.buttons["shutter"].tap()
        expectation(for: NSPredicate(format: "label == '녹화 종료'"),evaluatedWith: app.buttons["shutter"])
        waitForExpectations(timeout: 20)
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(app.staticTexts["동영상을 사진 앱에 저장했어요"].waitForExistence(timeout: 60))
        XCTAssertEqual(app.buttons["shutter"].label,"녹화 시작")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let result=XCTAttachment(screenshot: app.screenshot())
        result.name="front-video-background-finished"; result.lifetime = .keepAlways; add(result)
        #endif
    }

    /// The whole live flow on the simulator: the app plays the cat sample as its camera.
    @MainActor func testSimulatedCameraPhotoAndRecording() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Device tests use the real camera")
        #else
        let app=XCUIApplication()
        app.launchArguments=["--no-ads","--simulated-camera"]+korean
        app.launch()
        let shutter=app.buttons["shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 30))
        expectation(for: NSPredicate(format: "enabled == true"),evaluatedWith: shutter)
        waitForExpectations(timeout: 20)
        XCTAssertTrue(app.staticTexts["LIVE"].exists)
        app.buttons["reset-controls"].tap()
        shutter.tap()
        allowPhotos()
        XCTAssertTrue(app.staticTexts["사진 앱에 저장했어요"].waitForExistence(timeout: 90))

        app.buttons["mode-video"].tap()
        waitSelected(app.buttons["mode-video"])
        shutter.tap()
        expectation(for: NSPredicate(format: "label == '녹화 종료'"),evaluatedWith: shutter)
        waitForExpectations(timeout: 90)
        for locked in ["mode-photo","compare","recent-capture","전후면 카메라 전환","앱 정보와 샘플 출처"] {
            XCTAssertFalse(app.buttons[locked].isEnabled,"\(locked) must be locked while recording")
        }
        app.buttons["pattern-crossLarge"].tap()
        waitSelected(app.buttons["pattern-crossLarge"])
        let before=dial(in: app).value as? String
        dragDial(in: app,toRight: false)
        XCTAssertNotEqual(dial(in: app).value as? String,before)
        sleep(2)
        shoot(app,"recording")
        shutter.tap()
        XCTAssertTrue(app.staticTexts["동영상을 사진 앱에 저장했어요"].waitForExistence(timeout: 60))
        XCTAssertEqual(shutter.label,"녹화 시작")
        app.buttons["recent-capture"].tap()
        XCTAssertTrue(app.navigationBars["최근 촬영"].waitForExistence(timeout: 10))
        assertVideoVisible(in: app)
        app.buttons["닫기"].tap()
        app.buttons["mode-photo"].tap()
        app.buttons["reset-controls"].tap()
        #endif
    }

    /// Every language, the denied-camera screen and the largest text keep the controls on screen.
    @MainActor func testLanguagesDeniedCameraAndLargeText() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses simulated camera states")
        #else
        let words=[("ko","쿼드라","설정 열기","앱 정보와 샘플 출처"),("en","Quadra","Open Settings","About and sample credits"),
                   ("ja","クアドラ","設定を開く","アプリ情報とサンプルの出典")]
        for (language,quadra,settings,about) in words {
            let locale=["-AppleLanguages","(\(language))"]
            let app=XCUIApplication()
            app.launchArguments=["--no-ads","--simulated-camera"]+locale
            app.launch()
            XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 30))
            app.buttons["reset-controls"].tap()
            XCTAssertEqual(app.buttons["pattern-quadra"].label,quadra)
            sleep(1)
            checkLayout(app); shoot(app,"\(language)-main")
            app.buttons[about].tap()
            XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10))
            sleep(1); shoot(app,"\(language)-info")
            app.terminate()

            app.launchArguments=["--no-ads","--camera-denied"]+locale
            app.launch()
            XCTAssertTrue(app.buttons[settings].waitForExistence(timeout: 30))
            XCTAssertFalse(app.buttons["shutter"].isEnabled)
            shoot(app,"\(language)-denied")
            app.terminate()

            app.launchArguments=["--no-ads","--simulated-camera","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]+locale
            app.launch()
            XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 30))
            sleep(1)
            checkLayout(app); shoot(app,"\(language)-large-text")
            app.terminate()
        }
        #endif
    }

    @MainActor private func checkLayout(_ app: XCUIApplication) {
        let screen=app.frame, preview=app.descendants(matching: .any).matching(identifier: "camera-preview").firstMatch.frame
        XCTAssertGreaterThan(preview.height,screen.height*0.35)
        for id in ["mode-photo","mode-video","pattern-quadra","pattern-crossLarge","pattern-diamond","compare","shutter","recent-capture","reset-controls"] {
            let frame=app.buttons[id].frame
            XCTAssertTrue(screen.contains(frame),"\(id) leaves the screen")
            XCTAssertFalse(frame.insetBy(dx: 1,dy: 1).intersects(preview),"\(id) covers the preview")
            XCTAssertGreaterThanOrEqual(min(frame.width,frame.height),43.5,"\(id) is too small to tap")
        }
    }

    @MainActor private func allowPhotos() {
        let allow=XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@",["Allow","허용"])).firstMatch
        if allow.waitForExistence(timeout: 15) { allow.tap() } // only on a fresh install
    }

    @MainActor private func waitSelected(_ button: XCUIElement) {
        expectation(for: NSPredicate(format: "selected == true"),evaluatedWith: button)
        waitForExpectations(timeout: 10)
    }

    @MainActor private func dial(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "glass-dial").firstMatch
    }

    // Run against a lit camera scene. Inspect the image area, excluding player
    // controls and navigation: opening an empty player must not count as playback.
    @MainActor private func assertVideoVisible(in app: XCUIApplication) {
        let visible=NSPredicate { _,_ in
            let screenshot=app.screenshot().image.cgImage!
            let area=CGRect(x: Double(screenshot.width)*0.15,y: Double(screenshot.height)*0.35,
                            width: Double(screenshot.width)*0.7,height: Double(screenshot.height)*0.25)
            guard let crop=screenshot.cropping(to: area) else { return false }
            var pixels=[UInt8](repeating: 0,count: 32*32*4)
            return pixels.withUnsafeMutableBytes { bytes in
                let context=CGContext(data: bytes.baseAddress,width: 32,height: 32,bitsPerComponent: 8,
                    bytesPerRow: 128,space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(crop,in: CGRect(x: 0,y: 0,width: 32,height: 32))
                let values=bytes.bindMemory(to: UInt8.self)
                let lit=(0..<1024).filter { max(values[$0*4],values[$0*4+1],values[$0*4+2])>20 }.count
                return lit>102
            }
        }
        let result=XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible,object: nil)],timeout: 30)
        XCTAssertEqual(result,.completed,"The playback image area is black")
    }

    @MainActor private func dragDial(in app: XCUIApplication, toRight: Bool) {
        let control=dial(in: app)
        let start=control.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.18))
        let end=control.coordinate(withNormalizedOffset: CGVector(dx: toRight ? 0.86 : 0.14,dy: 0.87))
        start.press(forDuration: 0.1,thenDragTo: end)
    }

    @MainActor func testSampleToFrontCamera() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires front and rear cameras on an iPhone")
        #else
        let app = XCUIApplication()
        app.launchArguments=["--no-ads","--sample"]+korean
        app.launch()
        XCTAssertTrue(app.buttons["카메라로 돌아가기"].waitForExistence(timeout: 15))
        app.buttons["카메라로 돌아가기"].tap()
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: app.buttons["shutter"])
        waitForExpectations(timeout: 20)
        app.buttons["전후면 카메라 전환"].tap()
        // Allow the new camera's first buffers to replace the previous frame.
        sleep(2)
        XCTAssertTrue(app.staticTexts["LIVE"].exists)
        XCTAssertTrue(app.buttons["shutter"].isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "front-camera-preview"
        attachment.lifetime = .keepAlways
        add(attachment)
        #endif
    }

    @MainActor func testLiveCameraAndFullResolutionCapture() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the attached physical iPhone")
        #else
        let app=XCUIApplication()
        app.launchArguments=["--no-ads","--device-validation"]+korean
        let monitor=addUIInterruptionMonitor(withDescription: "Camera permission") { alert in
            for title in ["Allow","OK","허용","확인"] {
                if alert.buttons[title].exists { alert.buttons[title].tap(); return true }
            }
            return false
        }
        app.launch()
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 20))
        app.tap()
        let ready=NSPredicate(format:"enabled == true")
        expectation(for: ready,evaluatedWith: app.buttons["shutter"])
        waitForExpectations(timeout: 20)
        XCTAssertTrue(app.staticTexts["LIVE"].exists)
        let preview=XCTAttachment(screenshot: app.screenshot())
        preview.name="physical-iphone-live"; preview.lifetime = .keepAlways; add(preview)
        app.buttons["shutter"].tap()
        app.buttons["control-relief"].tap()
        XCTAssertTrue(dial(in: app).waitForExistence(timeout: 5))
        dragDial(in: app,toRight: false)
        XCTAssertTrue(app.staticTexts["검증 사진 저장 완료"].waitForExistence(timeout: 45))
        app.buttons["reset-controls"].tap()
        let result=XCTAttachment(screenshot: app.screenshot())
        result.name="physical-iphone-after-capture"; result.lifetime = .keepAlways; add(result)
        removeUIInterruptionMonitor(monitor)
        #endif
    }

    @MainActor func testSampleControlsAndCapture() throws {
        let app = XCUIApplication()
        app.launchArguments=["--no-ads","--sample"]+korean
        app.launch()
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 15))
        let control=dial(in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let preview=app.descendants(matching: .any).matching(identifier: "camera-preview").firstMatch
        XCTAssertTrue(preview.exists)
        XCTAssertGreaterThanOrEqual(control.frame.minY,preview.frame.maxY)
        let initialPreviewFrame=preview.frame
        app.buttons["reset-controls"].tap()
        for key in ["thickness","relief","pitch","roundness"] {
            let tab=app.buttons["control-\(key)"]
            XCTAssertTrue(tab.isHittable,"Main control is hidden: \(key)")
            XCTAssertGreaterThanOrEqual(tab.frame.minY,preview.frame.maxY)
            tab.tap()
            let before=control.value as? String
            dragDial(in: app,toRight: true)
            XCTAssertNotEqual(control.value as? String,before,"Dial did not update \(key)")
            XCTAssertFalse(app.alerts.firstMatch.exists)
            XCTAssertEqual(preview.frame,initialPreviewFrame,"Choosing a control moved the preview")
        }
        // Coupled thickness/relief endpoint stays valid without an error popup.
        for (key,toRight) in [("thickness",true),("relief",false)] {
            app.buttons["control-\(key)"].tap()
            for _ in 0..<3 { dragDial(in: app,toRight: toRight) }
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
        app.buttons["reset-controls"].tap()
        app.buttons["control-relief"].tap()
        let controls=XCTAttachment(screenshot: app.screenshot())
        controls.name="unobstructed-protractor-controls"; controls.lifetime = .keepAlways; add(controls)
        app.buttons["compare"].tap()
        XCTAssertTrue(app.staticTexts["ORIGINAL"].exists)
        app.buttons["compare"].tap()
        XCTAssertTrue(app.staticTexts["YURI"].exists)
        app.buttons["shutter"].tap()
        allowPhotos()
        XCTAssertTrue(app.staticTexts["사진 앱에 저장했어요"].waitForExistence(timeout: 30))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "quadra-sample-camera"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// App Store pictures in each language, attached as store-<language>-N-<name>.
    /// The licensed cat sample plays as the camera.
    @MainActor func testAppStoreScreenshots() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses the simulated camera")
        #else
        for language in ["ko","en","ja"] {
            let app=XCUIApplication()
            app.launchArguments=["--no-ads","--simulated-camera","-AppleLanguages","(\(language))"]
            app.launch()
            let shutter=app.buttons["shutter"]
            XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 30))
            app.buttons["reset-controls"].tap()
            if language=="ko" { // fills the recent capture button; the relaunch clears the saved message
                shutter.tap(); allowPhotos(); sleep(4)
                app.terminate(); app.launch()
                XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 30))
            }
            sleep(4)
            shoot(app,"store-\(language)-1-quadra")

            app.buttons["compare"].tap()
            XCTAssertTrue(app.staticTexts["ORIGINAL"].waitForExistence(timeout: 30))
            sleep(1)
            shoot(app,"store-\(language)-2-original")
            app.buttons["compare"].tap()

            app.buttons["pattern-diamond"].tap()
            sleep(1)
            shoot(app,"store-\(language)-3-diamond")

            app.buttons["pattern-crossLarge"].tap()
            app.buttons["control-roundness"].tap()
            dragDial(in: app,toRight: true)
            sleep(1)
            shoot(app,"store-\(language)-4-scale")

            app.buttons["reset-controls"].tap()
            app.buttons["pattern-diamond"].tap()
            app.buttons["mode-video"].tap()
            sleep(1)
            shoot(app,"store-\(language)-5-video")
            shutter.tap()
            expectation(for: NSPredicate(format: "enabled == false"),evaluatedWith: app.buttons["mode-photo"])
            waitForExpectations(timeout: 60)
            sleep(4)
            shoot(app,"store-\(language)-6-recording")
            app.buttons["reset-controls"].tap()
            app.terminate()
        }
        #endif
    }

    @MainActor private func shoot(_ app: XCUIApplication,_ name: String) {
        let shot=XCTAttachment(screenshot: app.screenshot())
        shot.name=name; shot.lifetime = .keepAlways; add(shot)
    }
}
