import AppKit
import Darwin
import XCTest

final class SettingsUITests: XCTestCase {
  private let isolatedBundleIdentifier =
    "com.zime.inputmethod.ZIME.local-build.settings"

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor
  func testFiveSettingsPagesRemainAlive() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    for name in ["Appearance", "Input", "翻译", "Dictionary", "Local Data"] {
      clickTab(name, in: app)
      XCTAssertNotEqual(app.state, .notRunning, "Settings exited after opening \(name)")
    }
  }

  @MainActor
  func testColdHostOpenBringsSettingsToForeground() async throws {
    let settingsURL = settingsApplicationURL().resolvingSymlinksInPath().standardizedFileURL
    try await terminateIsolatedSettings(at: settingsURL)
    // Terminating the launcher before observing activation can change the
    // frontmost application on macOS 15. Keep it alive through all checks.
    let launcher = launchForegroundFixture()
    defer { launcher.terminate() }
    let runningApplication = try await openSettingsWithoutActivation(
      at: settingsURL, from: launcher)
    // The build also contains a standalone Settings.app with this bundle ID.
    // Observe the exact embedded app opened above, as launchSettings does.
    let app = XCUIApplication(url: settingsURL)
    defer { _ = runningApplication.terminate() }

    XCTAssertEqual(
      runningApplication.bundleURL?.resolvingSymlinksInPath().standardizedFileURL,
      settingsURL,
      "Host-like open substituted a different Settings bundle")

    let activated = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isActive == true"), object: runningApplication)
    XCTAssertEqual(
      XCTWaiter.wait(for: [activated], timeout: 5), .completed,
      "Settings did not activate itself after the Host opened it without activation. "
        + "Opened PID=\(runningApplication.processIdentifier), "
        + "settings state=\(app.state.rawValue), launcher state=\(launcher.state.rawValue)")
    XCTAssertTrue(
      app.windows.firstMatch.waitForExistence(timeout: 5),
      "No window for embedded Settings at \(settingsURL.path), "
        + "opened PID=\(runningApplication.processIdentifier), state=\(app.state.rawValue)")
    XCTAssertTrue(
      app.windows.firstMatch.isHittable,
      "Cold-opened Settings window is hidden behind another app")
  }

  @MainActor
  func testReopenRestoresMinimizedSettingsWindow() async throws {
    let app = try launchSettings()
    defer { app.terminate() }

    let window = app.windows.firstMatch
    let minimize = window.buttons["_XCUI:MinimizeWindow"]
    XCTAssertTrue(minimize.waitForExistence(timeout: 3))
    minimize.click()
    let minimized = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isHittable == false"),
      object: window)
    XCTAssertEqual(XCTWaiter.wait(for: [minimized], timeout: 3), .completed)

    let launcher = launchForegroundFixture(environment: app.launchEnvironment)
    defer { launcher.terminate() }
    _ = try await openSettingsWithoutActivation(at: settingsApplicationURL(), from: launcher)
    let restored = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isHittable == true"),
      object: window)
    XCTAssertEqual(
      XCTWaiter.wait(for: [restored], timeout: 5),
      .completed,
      "Reopening Settings did not restore its minimized window to the foreground")
  }

  @MainActor
  func testReopenRaisesSettingsAboveControlledForegroundWindow() async throws {
    let app = try launchSettings()
    defer { app.terminate() }

    let coveringApp = launchForegroundFixture(environment: app.launchEnvironment)
    defer { coveringApp.terminate() }

    let settings = try XCTUnwrap(
      NSRunningApplication.runningApplications(
        withBundleIdentifier: isolatedBundleIdentifier
      ).first
    )
    let covered = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isActive == false"),
      object: settings
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [covered], timeout: 3),
      .completed,
      "The controlled fixture did not cover Settings"
    )

    _ = try await openSettingsWithoutActivation(at: settingsApplicationURL(), from: coveringApp)
    let raised = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isActive == true"),
      object: settings
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [raised], timeout: 5),
      .completed,
      "Reopening Settings did not activate it above another application"
    )
    XCTAssertTrue(
      app.windows.firstMatch.isHittable,
      "Reopened Settings remained hidden behind the controlled foreground window"
    )
  }

  @MainActor
  func testDeletingFocusedDictionaryRowsDoesNotCrash() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    clickTab("Dictionary", in: app)
    try exerciseFocusedDeletion(
      addLabel: "Add Custom words",
      fieldLabel: "Value",
      removeLabel: "Remove custom word",
      value: "Linnet UI test",
      in: app)
    try exerciseSingleFocusedDeletion(
      addLabel: "Add Custom words",
      fieldLabel: "code",
      removeLabel: "Remove custom word",
      value: "linnetui",
      in: app)
    try exerciseFocusedDeletion(
      addLabel: "Add Disabled English words",
      fieldLabel: "word",
      removeLabel: "Remove disabled word",
      value: "linnetuitest",
      in: app)
    try exerciseFocusedDeletion(
      addLabel: "Add Text Expander",
      fieldLabel: "Expansion",
      removeLabel: "Remove text expansion",
      value: "Linnet expansion test",
      in: app)
    try exerciseSingleFocusedDeletion(
      addLabel: "Add Text Expander",
      fieldLabel: "x;trigger",
      removeLabel: "Remove text expansion",
      value: "x;linnetui",
      in: app)
  }

  @MainActor
  func testAppearanceControlsAndPreviewRemainResponsive() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    clickTab("Appearance", in: app)

    for (identifier, label) in [
      ("paper_ledger", "Xuan"),
      ("moon_jade", "Moon"),
      ("sidecar_slate", "Slate"),
      ("clay_tiles", "Clay"),
      ("mist_jade", "Mist"),
      ("native_glass", "Soft Gray"),
      ("ink_cinnabar", "Ink"),
      ("macos", "Clear Blue"),
    ] {
      let theme = app.descendants(matching: .any)[
        "settings.appearance.theme.\(identifier)"]
      try reveal(theme, named: label, in: app)
      theme.click()
      XCTAssertTrue(theme.isSelected, "Theme was not selected after clicking \(label)")
      XCTAssertNotEqual(app.state, .notRunning)
    }
    try selectEachSegmentedOption(
      ["System", "Light", "Dark"],
      identifier: "settings.appearance.mode",
      in: app)
    try selectEachSegmentedOption(
      ["Full-row highlight", "Underline"],
      identifier: "settings.appearance.selectionEffect",
      in: app)
    try selectEachSegmentedOption(
      ["Rounded", "Square"],
      identifier: "settings.appearance.cornerStyle",
      in: app)

    let fontSize = app.sliders["settings.appearance.fontSize"]
    try reveal(fontSize, named: "Candidate font size", in: app)
    for (position, expectedValue) in [(0.0, "12"), (0.5, "22"), (1.0, "32")] {
      fontSize.adjust(toNormalizedSliderPosition: position)
      XCTAssertEqual(String(describing: fontSize.value), "Optional(\(expectedValue))")
      XCTAssertNotEqual(app.state, .notRunning)
    }

    try selectEachPopUpOption([
      "System Default",
      "Avenir Next + Hiragino Sans GB",
      "Helvetica Neue + Heiti SC",
      "Iowan Old Style + Songti SC",
      "Charter + Songti SC",
    ], identifier: "settings.appearance.typeface", in: app)
    try selectEachPopUpOption(
      ["3", "4", "5", "6", "7", "8", "9"],
      identifier: "settings.appearance.pageSize",
      in: app)
    try selectEachSegmentedOption(
      ["Horizontal", "Vertical"],
      identifier: "settings.appearance.chineseLayout",
      in: app)
    try selectEachSegmentedOption(
      ["Horizontal", "Vertical"],
      identifier: "settings.appearance.englishLayout",
      in: app)
    XCTAssertFalse(app.descendants(matching: .any)["settings.appearance.browsing"].exists)

    let preview = app.groups["Candidate window preview"]
    try reveal(
      preview,
      named: "Candidate window preview",
      in: app,
      acceptingVisiblePortion: true)
    XCTAssertTrue(preview.exists)
    XCTAssertFalse(
      app.descendants(matching: .any)[
        "settings.appearance.preview.chinese.disclosure"].exists)
    XCTAssertFalse(
      app.descendants(matching: .any)[
        "settings.appearance.preview.english.disclosure"].exists)
  }

  @MainActor
  func testInputAndEnglishControlsRemainResponsive() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    clickTab("Input", in: app)
    XCTAssertTrue(app.staticTexts["Full Pinyin"].exists)
    XCTAssertFalse(app.popUpButtons["Chinese scheme"].exists)
    try selectEachPopUpOption([
      "Enhanced learning (Recommended)",
      "Standard learning",
      "Turn off learning",
    ], in: app)
    try selectEachPopUpOption(["Semicolon (;)", "Vertical bar (|)"], in: app)
    for label in [
      "Suggest emoji candidates",
      "Use English punctuation by default",
    ] {
      try clickCheckBox(label, in: app)
    }
    try clickCheckBox(
      "Prefer single characters in auxiliary-code lookup by default",
      in: app)
    try clickCheckBox("Caps Lock also locks uppercase", in: app)

    for label in [
      "Show IPA pronunciation",
      "Show bilingual candidate translations",
      "Show Smart English context suggestions",
      "Capitalize sentence starts",
      "Learn from English selections",
      "Add a trailing space when Space selects an English candidate",
    ] {
      try clickCheckBox(label, in: app)
    }
    for action in ["switchSourceTranslation", "commitRawInput", "smartComplete"] {
      XCTAssertTrue(app.buttons["settings.shortcuts.\(action)"].exists)
    }
    XCTAssertFalse(app.popUpButtons["Tab key"].exists)
    XCTAssertFalse(app.popUpButtons["Commit translation"].exists)

  }

  @MainActor
  func testTranslationDraftControlsDoNotRequestOrSaveCredentials() throws {
    let app = try launchSettings()
    defer { app.terminate() }
    clickTab("翻译", in: app)
    let annotations = app.checkBoxes["settings.translation.fullAnnotations"]
    try reveal(annotations, named: "Full translation annotations", in: app)
    let original = String(describing: annotations.value)
    annotations.click()
    XCTAssertNotEqual(String(describing: annotations.value), original)
    try selectEachPopUpOption(
      ["DeepL", "百度翻译", "腾讯翻译", "OpenAI 兼容接口"],
      identifier: "settings.translation.provider", in: app)
    XCTAssertTrue(app.textFields["settings.translation.endpoint"].exists)
    XCTAssertTrue(app.textFields["settings.translation.model"].exists)
    XCTAssertTrue(app.secureTextFields["settings.translation.key"].exists)
    // Draft-only UI: never press Test Connection, Apply or credential deletion.
    app.windows.firstMatch.buttons["_XCUI:CloseWindow"].click()
    let discard = app.sheets.buttons["Discard Changes"].firstMatch
    XCTAssertTrue(discard.waitForExistence(timeout: 3))
    discard.click()
  }

  @MainActor
  func testShortcutRecorderRejectsConflictsAndCancelsRecording() throws {
    let app = try launchSettings()
    defer { app.terminate() }
    clickTab("Input", in: app)
    let reset = app.buttons["Reset candidate shortcuts"]
    try reveal(reset, named: "Reset candidate shortcuts", in: app)
    reset.click()
    let complete = app.buttons["settings.shortcuts.smartComplete"]
    let original = String(describing: complete.value)
    complete.click()
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertTrue(app.staticTexts[
      "This shortcut is already assigned to another candidate action."].exists)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertEqual(String(describing: complete.value), original)
  }

  @MainActor
  func testCloseGuardKeepsAndDiscardsDraft() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    clickTab("Input", in: app)
    try clickCheckBox("Suggest emoji candidates", in: app)

    let close = app.buttons["_XCUI:CloseWindow"]
    XCTAssertTrue(close.waitForExistence(timeout: 3))
    close.click()
    let keepEditing = app.sheets.buttons["Keep Editing"].firstMatch
    XCTAssertTrue(keepEditing.waitForExistence(timeout: 3))
    keepEditing.click()
    XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 3))
    XCTAssertTrue(app.windows.firstMatch.isHittable)

    close.click()
    let discard = app.sheets.buttons["Discard Changes"].firstMatch
    XCTAssertTrue(discard.waitForExistence(timeout: 3))
    discard.click()
    let windowHidden = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isHittable == false"),
      object: app.windows.firstMatch)
    XCTAssertEqual(XCTWaiter.wait(for: [windowHidden], timeout: 3), .completed)
  }

  @MainActor
  func testDataControlsAndCancellationPathsRemainResponsive() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    clickTab("Local Data", in: app)

    XCTAssertFalse(app.descendants(matching: .any)["settings.data.coreUpdate"].exists)
    XCTAssertTrue(app.links["settings.data.zimeReleases"].exists)
    XCTAssertFalse(app.buttons["Check Again"].exists)
    XCTAssertFalse(app.popUpButtons["settings.data.downloadSource"].exists)

    try expandDisclosure(.manual, in: app)

    try selectEachPopUpOption([
      "Keep latest 10 verified backups",
      "Keep latest 30 verified backups",
      "Keep latest 100 verified backups",
    ], identifier: "settings.data.retention", in: app)

    for _ in 0..<2 {
      for label in [
        "Custom words",
        "Disabled words",
        "Text Expander",
        "Chinese learning",
        "English words learned in Chinese mode",
        "English learning",
      ] {
        try clickCheckBox(label, in: app)
      }
    }

    // The same SwiftUI Menu is a pop-up button on macOS 15.
    let menu = app.menuButtons["Clear Learning"]
    let clearLearning = menu.exists ? menu : app.popUpButtons["Clear Learning"]
    try reveal(clearLearning, named: "Clear Learning", in: app)
    XCTAssertTrue(clearLearning.isEnabled)
    for option in ["Chinese…", "English…", "Chinese and English…"] {
      clearLearning.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
      let item = app.menuItems[option]
      XCTAssertTrue(item.waitForExistence(timeout: 3))
      item.click()
      try cancelConfirmation("Clear selected learning data?", in: app)
    }

    let importExisting = app.buttons["Import Existing"]
    if importExisting.exists, importExisting.isEnabled {
      try reveal(importExisting, named: "Import Existing", in: app)
      importExisting.click()
      try cancelConfirmation("Import existing Rime / Hallelujah data?", in: app)
    }

    try openAndCancelPanel(button: "Export…", title: "Export ZIME Data", in: app)
    try openAndCancelPanel(button: "Import…", title: "Import ZIME Data", in: app)

    let restore = app.buttons["Restore"].firstMatch
    if restore.exists, restore.isEnabled {
      try reveal(restore, named: "Restore", in: app)
      restore.click()
      try cancelConfirmation("Restore this verified backup?", in: app)
    }

    try expandDisclosure(.diagnostics, in: app)
    let refresh = app.buttons["Refresh"]
    try reveal(refresh, named: "Refresh", in: app)
    try waitUntilEnabled(refresh, timeout: 10)
    refresh.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    try waitUntilEnabled(refresh, timeout: 10)
    try openAndCancelPanel(button: "Save…", title: "Export ZIME Diagnostics", in: app)

    XCTAssertFalse(app.buttons["Update Language Data"].exists)
    XCTAssertFalse(app.checkBoxes["Sync learned words with iCloud Drive"].exists)
    XCTAssertFalse(app.buttons["Sync Learning Now"].exists)
    XCTAssertTrue(app.buttons["Open Data Folder"].exists)
    XCTAssertTrue(app.buttons["Copy Report"].exists)

    try selectEachPopUpOption([
      "Follow System",
      "简体中文",
      "English",
    ], identifier: "settings.interfaceLanguage", in: app,
      fixedViewport: app.windows.firstMatch)
    XCTAssertNotEqual(app.state, .notRunning)
  }

  @MainActor
  func testDataPageKeepsReleaseLinkVisibleAndDisclosesLocalTools() throws {
    let app = try launchSettings()
    defer { app.terminate() }

    clickTab("Local Data", in: app)

    XCTAssertTrue(app.links["settings.data.zimeReleases"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["settings.data.coreUpdate"].exists)

    for group in DataDisclosure.allCases {
      try expandDisclosure(group, in: app)
    }
  }

  @MainActor
  private func launchSettings() throws -> XCUIApplication {
    let isolatedHome = "/private/tmp/linnet-settings-ui-uat-active-\(getuid())"
    let isolatedHomeURL = URL(fileURLWithPath: isolatedHome, isDirectory: true)
      .standardizedFileURL
    XCTAssertNotEqual(
      isolatedHomeURL,
      FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL,
      "Settings UI tests must never use the real user home")
    XCTAssertTrue(FileManager.default.fileExists(
      atPath: isolatedHomeURL.appending(
        path: "Library/Application Support/ZIME/UserData/linnet_settings.json").path))

    let settingsURL = settingsApplicationURL()
    let path = settingsURL.path
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: path),
      "Embedded Settings.app is missing at \(path)")
    XCTAssertEqual(
      Bundle(url: settingsURL)?.bundleIdentifier,
      isolatedBundleIdentifier,
      "Settings UI tests require the isolated UAT preference domain")

    let app = XCUIApplication(url: settingsURL)
    app.launchEnvironment["HOME"] = isolatedHome
    app.launchEnvironment["CFFIXED_USER_HOME"] = isolatedHome
    app.launchArguments = [
      "-AppleLanguages", "(en)",
      "-AppleLocale", "en_US",
    ]
    app.launch()
    XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.windows.firstMatch.isHittable, "Settings window is hidden behind another app")
    return app
  }

  private func settingsApplicationURL() -> URL {
    let productsDirectory = Bundle(for: SettingsUITests.self).bundleURL
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    return productsDirectory
      .appending(path: "ZIME.app", directoryHint: .isDirectory)
      .appending(path: "Contents/Applications/Settings.app", directoryHint: .isDirectory)
  }

  @MainActor
  private func launchForegroundFixture(environment: [String: String] = [:]) -> XCUIApplication {
    let fixtureURL = Bundle.main.bundleURL.deletingLastPathComponent()
      .appending(path: "ForegroundFixture.app", directoryHint: .isDirectory)
    XCTAssertEqual(Bundle(url: fixtureURL)?.bundleIdentifier,
      "com.zime.inputmethod.ZIME.local-build.foreground")
    let launcher = XCUIApplication(url: fixtureURL)
    launcher.launchEnvironment = environment
    launcher.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
    launcher.launch()
    XCTAssertTrue(launcher.windows.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(launcher.state, .runningForeground,
      "The separate foreground fixture did not become active")
    return launcher
  }

  @MainActor
  private func openSettingsWithoutActivation(
    at settingsURL: URL, from launcher: XCUIApplication
  ) async throws -> NSRunningApplication {
    let openButton = launcher.buttons["Open Settings"]
    XCTAssertTrue(openButton.waitForExistence(timeout: 5))
    openButton.click()
    XCTAssertTrue(launcher.staticTexts["Settings open delivered"].waitForExistence(timeout: 5),
      "The fixture did not complete its isolated NSWorkspace open request")
    for _ in 0..<50 {
      if let settings = NSRunningApplication.runningApplications(
        withBundleIdentifier: isolatedBundleIdentifier
      ).first(where: {
        $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL ==
          settingsURL.resolvingSymlinksInPath().standardizedFileURL
      }) {
        return settings
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw SettingsUIFailure.reopenFailed
  }

  private func terminateIsolatedSettings(at settingsURL: URL) async throws {
    let exactApplications = {
      NSRunningApplication.runningApplications(
        withBundleIdentifier: self.isolatedBundleIdentifier
      ).filter {
        $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == settingsURL
      }
    }
    for application in exactApplications() {
      _ = application.terminate()
    }
    for _ in 0..<50 {
      if exactApplications().isEmpty {
        return
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    XCTFail("The isolated Settings fixture was already running and did not terminate")
  }

  @MainActor
  private func clickTab(_ name: String, in app: XCUIApplication) {
    let candidates = [
      app.tabBars.buttons[name],
      app.radioButtons[name],
      app.buttons[name],
    ]
    for candidate in candidates where candidate.waitForExistence(timeout: 2) {
      candidate.click()
      return
    }
    XCTFail("Settings tab is unavailable: \(name)")
  }

  private enum DataDisclosure: String, CaseIterable {
    case manual = "Manual recovery & transfer"
    case diagnostics = "Diagnostics"

    var identifier: String {
      self == .manual ? "settings.data.manualDisclosure" : "settings.data.diagnosticsDisclosure"
    }

    var childButton: String { self == .manual ? "Import Existing" : "Copy Report" }
  }

  @MainActor
  private func expandDisclosure(_ group: DataDisclosure, in app: XCUIApplication) throws {
    // SwiftUI exposes the header as a disclosure triangle on macOS 26 and
    // as a button on earlier systems. Exercise the header away from its arrow.
    let triangle = app.descendants(matching: .disclosureTriangle)[group.identifier]
    let control = triangle.exists ? triangle : app.buttons[group.rawValue]
    try reveal(control, named: group.rawValue, in: app)
    let child = app.buttons[group.childButton]
    XCTAssertFalse(child.exists, "\(group.rawValue) was expanded before the user requested it")
    control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    XCTAssertTrue(child.waitForExistence(timeout: 3),
      "\(group.rawValue) did not reveal \(group.childButton) after clicking its header")
  }

  @MainActor
  private func waitUntilEnabled(
    _ element: XCUIElement,
    timeout: TimeInterval
  ) throws {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"),
      object: element)
    XCTAssertEqual(
      XCTWaiter.wait(for: [expectation], timeout: timeout),
      .completed,
      "Control did not become enabled: \(element)")
  }

  @MainActor
  private func replaceText(
    in field: XCUIElement,
    named name: String,
    with value: String,
    in app: XCUIApplication
  ) throws {
    try reveal(field, named: name, in: app)
    field.click()
    field.typeKey("a", modifierFlags: [.command])
    field.typeKey(.delete, modifierFlags: [])
    field.typeText(value)
  }

  @MainActor
  private func cancelConfirmation(
    _ title: String,
    in app: XCUIApplication
  ) throws {
    let sheet = app.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3), "Missing confirmation: \(title)")
    XCTAssertTrue(
      sheet.descendants(matching: .any)[title].exists,
      "Unexpected confirmation sheet")
    let cancel = sheet.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 3))
    cancel.click()
    try waitForDismissal(sheet, named: title)
  }

  @MainActor
  private func openAndCancelPanel(
    button label: String,
    title: String,
    in app: XCUIApplication
  ) throws {
    let button = app.buttons[label]
    try reveal(button, named: label, in: app)
    try waitUntilEnabled(button, timeout: 10)
    button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    let panel = app.dialogs.firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 3), "Missing panel: \(title)")
    let cancel = panel.buttons["Cancel"].firstMatch
    XCTAssertTrue(
      cancel.waitForExistence(timeout: 3),
      "Unexpected file panel for: \(title)")
    cancel.click()
    try waitForDismissal(panel, named: title)
  }

  @MainActor
  private func waitForDismissal(_ element: XCUIElement, named name: String) throws {
    let dismissed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == false"), object: element)
    XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 3), .completed,
      "\(name) did not close after cancellation")
  }

  @MainActor
  private func exerciseFocusedDeletion(
    addLabel: String,
    fieldLabel: String,
    removeLabel: String,
    value: String,
    in app: XCUIApplication
  ) throws {
    let add = app.buttons[addLabel]
    try reveal(add, named: addLabel, in: app)
    let fields = app.textFields.matching(NSPredicate(
      format: "placeholderValue == %@ OR label == %@ OR identifier == %@",
      fieldLabel,
      fieldLabel,
      fieldLabel))
    let removes = app.buttons.matching(NSPredicate(
      format: "label == %@ OR identifier == %@", removeLabel, removeLabel))
    let originalCount = fields.count
    let originalRemoveCount = removes.count

    for offset in 0..<3 {
      try reveal(add, named: addLabel, in: app)
      add.click()
      let added = fields.element(boundBy: originalCount + offset)
      XCTAssertTrue(added.waitForExistence(timeout: 3))
      let visible = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "isHittable == true"), object: added)
      XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 3), .completed,
        "Add did not reveal \(fieldLabel)")
      let fieldY = added.frame.minY
      // Typing through the application must reach the new field without a click.
      let typed = "entry\(offset)"
      app.typeText(typed)
      let edited = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value == %@", typed), object: added)
      XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 3), .completed,
        "Add did not focus \(fieldLabel). \(added.debugDescription)")
      XCTAssertTrue(app.scrollViews["settings.page.scroll"].firstMatch.frame.contains(added.frame))
      if fieldLabel == "Value", originalCount == 0, offset == 0 {
        // The first draft starts blank. Typing the value alone raises the
        // missing-code warning without inserting a row above the editor.
        XCTAssertEqual(added.frame.minY, fieldY, accuracy: 3,
          "Validation shifted the first dictionary field while typing")
      }
    }
    XCTAssertEqual(fields.count, originalCount + 3)

    for offset in [1, 1, 0] {
      let focusedField = fields.element(boundBy: originalCount + offset)
      XCTAssertTrue(focusedField.waitForExistence(timeout: 3))
      focusedField.click()
      focusedField.typeText(value)

      let focusedRowRemove = removes.element(boundBy: originalRemoveCount + offset)
      XCTAssertTrue(focusedRowRemove.waitForExistence(timeout: 3))
      focusedRowRemove.click()
      app.typeKey(.tab, modifierFlags: [])
      app.typeKey(.tab, modifierFlags: [.shift])
      XCTAssertNotEqual(
        app.state,
        .notRunning,
        "Settings exited after removing a focused row")
    }
    XCTAssertEqual(fields.count, originalCount)

    for _ in 0..<6 {
      try reveal(add, named: addLabel, in: app)
      add.click()
    }
    XCTAssertEqual(removes.count, originalRemoveCount + 6)
    for remaining in (1...6).reversed() {
      let addedRow = removes.element(boundBy: originalRemoveCount)
      try reveal(addedRow, named: removeLabel, in: app)
      addedRow.click()
      XCTAssertEqual(removes.count, originalRemoveCount + remaining - 1)
    }
    XCTAssertEqual(fields.count, originalCount)
  }

  @MainActor
  private func exerciseSingleFocusedDeletion(
    addLabel: String,
    fieldLabel: String,
    removeLabel: String,
    value: String,
    in app: XCUIApplication
  ) throws {
    let add = app.buttons[addLabel]
    try reveal(add, named: addLabel, in: app)
    let fields = app.textFields.matching(NSPredicate(
      format: "placeholderValue == %@ OR label == %@ OR identifier == %@",
      fieldLabel,
      fieldLabel,
      fieldLabel))
    let removes = app.buttons.matching(NSPredicate(
      format: "label == %@ OR identifier == %@", removeLabel, removeLabel))
    let originalFieldCount = fields.count
    let originalRemoveCount = removes.count

    add.click()
    let field = fields.element(boundBy: originalFieldCount)
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    field.click()
    field.typeText(value)
    let remove = removes.element(boundBy: originalRemoveCount)
    XCTAssertTrue(remove.waitForExistence(timeout: 3))
    remove.click()
    app.typeKey(.tab, modifierFlags: [])
    XCTAssertNotEqual(app.state, .notRunning)
    XCTAssertEqual(fields.count, originalFieldCount)
  }

  @MainActor
  private func selectEachPopUpOption(
    _ options: [String],
    identifier: String? = nil,
    in app: XCUIApplication,
    fixedViewport: XCUIElement? = nil
  ) throws {
    let predicate = NSPredicate(format: "value IN %@", options)
    for option in options {
      let popUp = identifier.map { app.popUpButtons[$0] }
        ?? app.popUpButtons.matching(predicate).firstMatch
      if let fixedViewport {
        XCTAssertTrue(popUp.exists)
        XCTAssertTrue(fixedViewport.frame.contains(popUp.frame),
          "Fixed popup is outside its window: \(identifier ?? option)")
      } else {
        try reveal(popUp, named: identifier ?? option, in: app)
      }
      XCTAssertTrue(popUp.isEnabled)
      // Expanded SwiftUI disclosures can report false isHittable for a visibly
      // exposed child. Verify the actual mouse/menu/value path, not that hint.
      popUp.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
      let menuItem = app.menuItems[option]
      XCTAssertTrue(menuItem.waitForExistence(timeout: 3), "Missing menu item: \(option)")
      menuItem.click()
      let selected = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value == %@", option), object: popUp)
      XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 3), .completed,
        "The popup did not select \(option)")
      XCTAssertNotEqual(app.state, .notRunning, "Settings exited after choosing \(option)")
    }
  }

  @MainActor
  private func selectEachSegmentedOption(
    _ options: [String],
    identifier: String,
    in app: XCUIApplication
  ) throws {
    let container = app.descendants(matching: .any)[identifier]
    for option in options {
      let selected = container.descendants(matching: .radioButton)[option]
      try reveal(selected, named: option, in: app)
      selected.click()
      XCTAssertEqual(String(describing: selected.value), "Optional(1)")
      XCTAssertNotEqual(app.state, .notRunning)
    }
  }

  @MainActor
  private func clickCheckBox(
    _ label: String,
    in app: XCUIApplication
  ) throws {
    let checkBox = app.checkBoxes[label]
    try reveal(checkBox, named: label, in: app)
    let valueBeforeClick = String(describing: checkBox.value)
    checkBox.click()
    XCTAssertNotEqual(
      String(describing: checkBox.value),
      valueBeforeClick,
      "Settings did not change after toggling \(label)")
    XCTAssertNotEqual(app.state, .notRunning, "Settings exited after toggling \(label)")
  }

  @MainActor
  private func reveal(
    _ element: XCUIElement,
    named name: String,
    in app: XCUIApplication,
    acceptingVisiblePortion: Bool = false
  ) throws {
    let scrollView = app.scrollViews["settings.page.scroll"]
    for direction in [-1.0, 1.0] {
      for _ in 0..<12 {
        guard scrollView.exists else { break }
        let viewport = scrollView.frame.insetBy(dx: 0, dy: 12)
        let maximumStep = viewport.height / 2
        var deltaY = direction * maximumStep
        if element.exists {
          let frame = element.frame
          let hittable = element.isHittable
          let isVisible = acceptingVisiblePortion
            ? viewport.intersects(frame) && hittable
            : viewport.contains(frame)
          if isVisible { return }
          print("Reveal \(name): frame=\(frame), viewport=\(viewport), hittable=\(hittable)")
          // Center the target instead of jumping over its visible interval.
          // Visibility belongs here; each interaction verifies its actual result.
          deltaY = min(max(viewport.midY - frame.midY, -maximumStep), maximumStep)
          if abs(deltaY) < 1 { break }
        }
        scrollView.scroll(byDeltaX: 0, deltaY: deltaY)
      }
    }
    let viewport = scrollView.exists
      ? scrollView.frame.insetBy(dx: 0, dy: 12)
      : CGRect.null
    print(app.debugDescription)
    let state = element.exists
      ? "isEnabled=\(element.isEnabled), isHittable=\(element.isHittable), frame=\(element.frame)"
      : "element not found in the accessibility tree"
    XCTFail(
      "Settings control is unavailable: \(name); "
        + "\(state), viewport=\(viewport)")
  }

  private enum SettingsUIFailure: Error {
    case reopenFailed
  }
}
