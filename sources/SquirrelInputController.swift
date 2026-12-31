//
//  SquirrelInputController.swift
//  Squirrel
//
//  Created by Leo Liu on 5/7/24.
//

import Carbon
import InputMethodKit
import OSLog

final class SquirrelInputController: IMKInputController {
  // Structural lifecycle diagnostics only: never record keys, candidate text,
  // client/app identity, document content or clipboard contents.
  private static let lifecycleLog = Logger(subsystem: "com.zime.inputmethod.ZIME", category: "InputLifecycle")
  static let keyRollOver = 50
  static var unknownAppCount: UInt = 0

  weak var activeClient: IMKTextInput?
  let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee
  var zimeAPI: ZimeApiV1? { zime_api_v1(rime_get_api_stdbool())?.pointee }
  private var preedit: String = ""
  private var selRange: NSRange = .empty
  private var caretPos: Int = 0
  var nativeKeyboardComposer: SquirrelNativeKeyboardComposer?
  var nativeKeyboardLayoutName: String?
  private var modifierTransitions = SquirrelModifierTransitionState(hardwareFlags: [])
  var sessionLease: LinnetRimeSessionLease?
  var session: RimeSessionId { sessionLease?.identifier ?? 0 }
  var inputModeIdentity: LinnetCandidatePresentation.InputModeIdentity?
  private var systemInputModeIdentifier: String?
  var bilingualTranslationMode = false
  var bilingualSourceSnapshot: CandidateSnapshot?
  var bilingualCandidates = LinnetCandidatePresentation.TranslationCandidates()
  let candidateTranslator = ZIMECandidateTranslator()
  private var inlinePreedit = false
  private var inlineCandidate = false
  // for chord-typing
  var chordKeyCodes: [UInt32] = .init(repeating: 0, count: SquirrelInputController.keyRollOver)
  var chordModifiers: [UInt32] = .init(repeating: 0, count: SquirrelInputController.keyRollOver)
  var chordKeyCount: Int = 0
  var chordTimer: Timer?
  var chordDuration: TimeInterval = 0
  var currentApp: String = ""

  // InputMethodKit ingress; stateful decisions remain in their typed owners.
  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    guard let event,
      let senderClient = sender as? IMKTextInput
    else { return false }
    activeClient = senderClient
    // A Settings data transaction can keep this controller alive after
    // cleanup_all_sessions + finalize. Pass input through until Host has
    // initialized a fresh runtime; a stale session ID is never queried.
    guard NSApp.squirrelAppDelegate.canAcceptRimeInput else { return false }
    let modifiers = event.modifierFlags

    if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
      handleCompositionMouseDown(
        event: event,
        client: senderClient)
      return false
    }

    guard ensureReadySession(for: senderClient) else { return false }
    synchronizeSystemInputMode()

    if let app = senderClient.bundleIdentifier(), currentApp != app {
      currentApp = app
      updateAppOptions()
    }
    return dispatchReadyEvent(
      event,
      modifiers: modifiers)
  }

  /// Dispatches an event only after the active client and Rime lease have been
  /// validated by `handle`. It owns no activation or recovery fallback.
  private func dispatchReadyEvent(
    _ event: NSEvent,
    modifiers: NSEvent.ModifierFlags
  ) -> Bool {
    switch event.type {
    case .flagsChanged:
      for transition in modifierTransitions.transitions(
        keyCode: event.keyCode,
        modifiers: modifiers
      ) {
        _ = processKey(
          transition.keycode,
          modifiers: transition.modifiers)
      }
      rimeUpdate()
      return false

    case .keyDown:
      if let bilingualHandled = handleBilingualKeyDown(
        event,
        modifiers: modifiers) {
        if bilingualHandled {
          acknowledgeConsumedCandidateChord(event, modifiers: modifiers)
        }
        return bilingualHandled
      }
      // translate osx keyevents to rime keyevents; special physical keys do
      // not require a client-provided character payload.
      let input = SquirrelKeycode.osxKeyEventToRime(event)
      if let handled = handleNativeKeyboardEvent(event, input: input) { return handled }
      let deadKey = modifiers.isDisjoint(with: [.command, .control])
        && (server()?.lastKeyEventWasDeadKey() ?? false)
      if input.keycode != UInt32(XK_VoidSymbol) {
        observeSmartEnglishDocumentStart(modifiers: modifiers)
        let rimeModifiers = SquirrelKeycode.osxModifiersToRime(modifiers: modifiers)
        let handled = processKey(
          input.keycode,
          modifiers: rimeModifiers)
        if !handled, input.nativeText || deadKey {
          commitCurrentComposition()
          return deadKey ? beginNativeKeyboardComposition(event) : false
        }
        rimeUpdate()
        return handled
      }
      if input.nativeText || deadKey {
        // Rime must observe a physical nonmodifier key even when its Unicode
        // text has no keysym, so Shift release remains a chord rather than tap.
        _ = processKey(UInt32(XK_VoidSymbol),
          modifiers: SquirrelKeycode.osxModifiersToRime(modifiers: modifiers))
        commitCurrentComposition()
        if deadKey { return beginNativeKeyboardComposition(event) }
      }
      return false

    default:
      return false
    }
  }

  /// Rime still receives physical modifier edges. A Host-owned chord must also
  /// retire ascii_composer's pending tap; otherwise Shift's later release can
  /// be mistaken for an isolated mode-switch gesture. A nonmodifier key-up is
  /// sufficient to retire the tap and never inserts or selects a candidate.
  private func acknowledgeConsumedCandidateChord(
    _ event: NSEvent, modifiers: NSEvent.ModifierFlags
  ) {
    guard !modifiers.isDisjoint(with: [.shift, .control, .option, .command]),
      sessionIsCurrent() else { return }
    let key = SquirrelKeycode.osxKeycodeToRime(
      keycode: event.keyCode, keychar: event.charactersIgnoringModifiers?.first,
      shift: modifiers.contains(.shift), caps: modifiers.contains(.capsLock))
    guard key != UInt32(XK_VoidSymbol) else { return }
    _ = rimeAPI.process_key(session, Int32(key),
      Int32(SquirrelKeycode.osxModifiersToRime(modifiers: modifiers) | kReleaseMask.rawValue))
  }

  override func recognizedEvents(_ sender: Any!) -> Int {
    return Int(NSEvent.EventTypeMask.Element(
      arrayLiteral: .keyDown, .flagsChanged,
      .leftMouseDown, .rightMouseDown, .otherMouseDown).rawValue)
  }

  override func mouseDown(
    onCharacterIndex index: Int,
    coordinate point: NSPoint,
    withModifier flags: Int,
    continueTracking keepTracking: UnsafeMutablePointer<ObjCBool>!,
    client sender: Any!
  ) -> Bool {
    keepTracking?.pointee = false
    guard let targetClient = sender as? IMKTextInput else { return false }
    activeClient = targetClient
    commitCompositionIfClickIsOutside(
      characterIndex: index,
      client: targetClient)
    // The click still belongs to the host application; committing composition
    // must never swallow its caret/selection action.
    return false
  }

  override func activateServer(_ sender: Any!) {
    Self.lifecycleLog.info("activateServer")
    guard let activatingClient = sender as? IMKTextInput else { return }
    inputModeIdentity = nil
    finishNativeKeyboardComposition(to: activeClient)
    nativeKeyboardComposer = nil
    activeClient = activatingClient
    // This callback precedes the first event even when Rime is temporarily
    // suspended. Rebasing during recovery from the first flagsChanged event
    // would sample post-event hardware and swallow that Shift/Caps gesture.
    resetModifierEpoch()
    if let panel = NSApp.squirrelAppDelegate.panel {
      panel.unbind(controller: self)
      panel.bind(controller: self)
      panel.updateAppearance(client: activatingClient as? NSObjectProtocol)
    }
    guard NSApp.squirrelAppDelegate.canAcceptRimeInput else {
      retireSessionLease()
      return
    }
    guard ensureReadySession(for: activatingClient) else { return }
    synchronizeSystemInputMode()
    applyKeyboardLayout()
    preedit = ""
    // Establish the silent activation baseline before any user gesture. The
    // next schema change is then real interaction feedback, not discovery.
    rimeUpdate()
    NSApp.squirrelAppDelegate.inputSourceDidActivate(session: session)
  }

  func applyKeyboardLayout() {
    guard let activeClient else { return }
    let configured = NSApp.squirrelAppDelegate.config?.getString("keyboard_layout")
    nativeKeyboardLayoutName = LinnetInputActivationPolicy.keyboardLayoutName(configured: configured)
    if let keyboardLayout = nativeKeyboardLayoutName {
      activeClient.overrideKeyboard(withKeyboardNamed: keyboardLayout)
    }
  }

  /// The two macOS input modes share one Rime profile and learning store. The
  /// selected mode owns only the Simplified/Traditional output projection.
  private func synchronizeSystemInputMode() {
    guard sessionIsCurrent(),
      let identifier = LinnetInputSourceRegistration.currentInputSourceID(),
      identifier != systemInputModeIdentifier
    else { return }
    switch identifier {
    case SquirrelApp.primaryInputSourceIdentifier:
      rimeAPI.set_option(session, "traditionalization", false)
    case SquirrelApp.traditionalInputSourceIdentifier:
      rimeAPI.set_option(session, "traditionalization", true)
    default:
      return
    }
    systemInputModeIdentifier = identifier
  }

  override init!(server: IMKServer!, delegate: Any!, client: Any!) {
    self.activeClient = client as? IMKTextInput
    super.init(server: server, delegate: delegate, client: client)
    createSession(client: activeClient)
  }

  override func deactivateServer(_ sender: Any!) {
    Self.lifecycleLog.info("deactivateServer pending=\(self.hasPendingRimeInput, privacy: .public)")
    candidateTranslator.cancel()
    guard let deactivatingClient = sender as? IMKTextInput else { return }
    inputModeIdentity = nil
    systemInputModeIdentifier = nil
    bilingualTranslationMode = false
    bilingualSourceSnapshot = nil
    bilingualCandidates.reset()
    clearChord()
    // Retire the old client before calling back into it. A synchronous native
    // activation triggered by the commit then becomes the sole new owner.
    activeClient = nil
    NSApp.squirrelAppDelegate.panel?.unbind(controller: self)
    finishNativeKeyboardComposition(to: deactivatingClient)
    commitRawComposition(to: deactivatingClient)
  }

  override func hidePalettes() {
    if hasPendingRimeInput { Self.lifecycleLog.info("hidePalettes with pending composition") }
    candidateTranslator.cancel()
    NSApp.squirrelAppDelegate.panel?.hide(controller: self)
    super.hidePalettes()
  }

  /*!
   @method
   @abstract   Called when a user action was taken that ends an input session.
   Typically triggered by the user selecting a new input method
   or keyboard layout.
   @discussion When this method is called your controller should send the
   current input buffer to the client via a call to
   insertText:replacementRange:.  Additionally, this is the time
   to clean up if that is necessary.
   */
  override func commitComposition(_ sender: Any!) {
    Self.lifecycleLog.info("commitComposition pending=\(self.hasPendingRimeInput, privacy: .public)")
    guard let targetClient = sender as? IMKTextInput else { return }
    commitActiveComposition(to: targetClient)
  }

  func commitCurrentComposition() {
    guard let targetClient = activeClient else { return }
    commitActiveComposition(to: targetClient)
  }

  override func menu() -> NSMenu! {
    NSApp.squirrelAppDelegate.makeInputMenu(actionTarget: self)
  }

  @objc func openSettings() {
    NSApp.squirrelAppDelegate.openSettings()
  }

  deinit {
    destroySession()
  }
}

extension SquirrelInputController {
  func currentSessionLease(
    matching expectedSession: RimeSessionId
  ) -> LinnetRimeSessionLease? {
    guard NSApp.squirrelAppDelegate.canAcceptRimeInput,
      activeClient != nil,
      let sessionLease,
      sessionLease.identifier == expectedSession,
      sessionLease.isCurrent(sessionExists: { rimeAPI.find_session($0) })
    else { return nil }
    return sessionLease
  }

  func ownsCurrentSession(
    _ expectedLease: LinnetRimeSessionLease
  ) -> Bool {
    NSApp.squirrelAppDelegate.canAcceptRimeInput &&
      activeClient != nil &&
      sessionLease == expectedLease &&
      expectedLease.isCurrent(sessionExists: { rimeAPI.find_session($0) })
  }

  /// Only the client knows its insertion point. Pass a single hint before the
  /// first key, without reading the text or disturbing known punctuation.
  private func observeSmartEnglishDocumentStart(modifiers: NSEvent.ModifierFlags) {
    guard inputModeIdentity?.schemaID == "linnet_en", inputModeIdentity?.asciiMode == false,
      NSApp.squirrelAppDelegate.activeSettingsDocument?.english.sentenceCapitalization == true,
      modifiers.isDisjoint(with: [.command, .control, .option]),
      let lease = sessionLease, rimeAPI.get_input(session)?.pointee == 0,
      activeClient?.selectedRange() == NSRange(location: 0, length: 0),
      ownsCurrentSession(lease)
    else { return }
    rimeAPI.set_property(lease.identifier, "linnet/host_document_start_v1", "1")
  }

  private func handleCompositionMouseDown(
    event: NSEvent,
    client targetClient: IMKTextInput
  ) {
    let screenPoint = event.window?.convertPoint(
      toScreen: event.locationInWindow) ?? event.locationInWindow
    var insideMarkedRange = ObjCBool(false)
    let index = targetClient.characterIndex(
      for: screenPoint,
      tracking: kIMKNearestBoundaryMode,
      inMarkedRange: &insideMarkedRange)
    commitCompositionIfClickIsOutside(
      characterIndex: index,
      spatiallyInsideMarkedRange: insideMarkedRange.boolValue,
      client: targetClient)
  }

  private func commitCompositionIfClickIsOutside(
    characterIndex: Int,
    spatiallyInsideMarkedRange: Bool? = nil,
    client targetClient: IMKTextInput
  ) {
    let markedRange = targetClient.markedRange()
    guard LinnetInputActivationPolicy.shouldCommitCompositionForClick(
        characterIndex: characterIndex,
        markedRange: markedRange,
        spatiallyInsideMarkedRange: spatiallyInsideMarkedRange)
    else { return }
    commitActiveComposition(to: targetClient)
  }

  /// Starts a controller modifier epoch from persistent hardware state.
  /// Momentary flags belong to the prior activation or Rime session generation
  /// and must not suppress the first real transition in the new epoch.
  func resetModifierEpoch() {
    modifierTransitions.reset(
      from: CGEventSource.flagsState(.combinedSessionState))
  }

  /// Applies the recovered session's schema-dependent presentation before the
  /// triggering event, without reporting recovery itself as a mode switch.
  func synchronizeRecoveredInputMode() -> Bool {
    guard sessionIsCurrent() else { return false }
    var status = RimeStatus_stdbool.rimeStructInit()
    guard rimeAPI.get_status(session, &status) else { return false }
    defer { _ = rimeAPI.free_status(&status) }
    guard let schemaID = status.schema_id.map({ String(cString: $0) }),
      !schemaID.isEmpty
    else { return false }
    let currentIdentity = LinnetCandidatePresentation.InputModeIdentity(
      schemaID: schemaID,
      asciiMode: status.is_ascii_mode)
    // A new lease has its own soft cursor and script options, even when the
    // client and selected macOS input mode have not changed.
    systemInputModeIdentifier = nil
    applyInputMode(.init(previous: inputModeIdentity, current: currentIdentity, restoring: true))
    return true
  }

  private func applyInputMode(_ update: LinnetCandidatePresentation.InputModeUpdate) {
    if let inputModeIdentity, inputModeIdentity != update.identity {
      finishNativeKeyboardComposition(to: activeClient)
    }
    inputModeIdentity = update.identity
    if update.reloadSchema {
      NSApp.squirrelAppDelegate.loadSettings(for: update.identity.schemaID)
      if let panel = NSApp.squirrelAppDelegate.panel {
        inlinePreedit =
          (panel.inlinePreedit && !rimeAPI.get_option(session, "no_inline")) ||
          rimeAPI.get_option(session, "inline")
        inlineCandidate =
          panel.inlineCandidate && !rimeAPI.get_option(session, "no_inline")
        rimeAPI.set_option(session, "soft_cursor", !inlinePreedit)
      }
    }
    if let modeLabel = update.notice, let panel = NSApp.squirrelAppDelegate.panel {
      panel.updateStatus(
        long: modeLabel,
        short: modeLabel,
        controller: self)
    }
  }

  var hasPendingRimeInput: Bool {
    guard activeClient != nil,
      sessionIsCurrent(), let input = rimeAPI.get_input(session)
    else { return false }
    return input.pointee != 0
  }

  var hasPendingInput: Bool {
    nativeKeyboardComposer?.isComposing == true || hasPendingRimeInput
  }

  /// Touches only the current lease immediately before librime reaps orphaned
  /// sessions. It never creates a session or changes composition state.
  func refreshSessionLeaseForStaleCleanup() {
    guard activeClient != nil else { return }
    _ = sessionIsCurrent()
  }

}

extension SquirrelInputController {

  private func rimeConsumeCommittedText(to targetClient: IMKTextInput?) {
    guard NSApp.squirrelAppDelegate.canAcceptRimeInput, sessionIsCurrent() else { return }
    var commitText = RimeCommit.rimeStructInit()
    if rimeAPI.get_commit(session, &commitText) {
      if let text = commitText.text {
        let committed = String(cString: text)
        bilingualTranslationMode = false
        bilingualSourceSnapshot = nil
        bilingualCandidates.reset()
        commit(string: committed, to: targetClient)
      }
      _ = rimeAPI.free_commit(&commitText)
    }
  }

  private func commitRawComposition(to targetClient: IMKTextInput?) {
    guard NSApp.squirrelAppDelegate.canAcceptRimeInput else {
      retireSessionLease()
      clearChord()
      return
    }
    guard sessionIsCurrent() else { return }
    _ = zimeAPI?.commit_raw_input(session)
    rimeConsumeCommittedText(to: targetClient)
  }

  /// The single active-session exit. Rime owns raw-input semantics; the panel
  /// independently rejects a hide from a controller it no longer presents.
  func commitActiveComposition(to targetClient: IMKTextInput) {
    clearChord()
    finishNativeKeyboardComposition(to: targetClient)
    commitRawComposition(to: targetClient)
    NSApp.squirrelAppDelegate.panel?.hide(controller: self)
  }

  // swiftlint:disable:next cyclomatic_complexity
  func rimeUpdate() {
    guard let updateClient = activeClient else { return }
    guard NSApp.squirrelAppDelegate.canAcceptRimeInput, sessionIsCurrent() else {
      retireSessionLease()
      clearChord()
      hidePalettes()
      return
    }
    rimeConsumeCommittedText(to: updateClient)

    var presentsModeTransition = false
    var status = RimeStatus_stdbool.rimeStructInit()
    if rimeAPI.get_status(session, &status) {
      let liveSchemaID = status.schema_id.map { String(cString: $0) }
      if let liveSchemaID {
        let currentIdentity = LinnetCandidatePresentation.InputModeIdentity(
          schemaID: liveSchemaID,
          asciiMode: status.is_ascii_mode)
        let update = LinnetCandidatePresentation.InputModeUpdate(
          previous: inputModeIdentity, current: currentIdentity, restoring: false)
        applyInputMode(update)
        presentsModeTransition = update.notice != nil
      }
      _ = rimeAPI.free_status(&status)
    }

    // Modifier and asynchronous annotation updates must not replace the
    // native spacing-accent preview with Rime's empty preedit.
    guard nativeKeyboardComposer?.isComposing != true else { return }

    var ctx = RimeContext_stdbool.rimeStructInit()
    if rimeAPI.get_context(session, &ctx) {
      // update preedit text
      let preedit = ctx.composition.preedit.map({ String(cString: $0) }) ?? ""
      guard let selectionStart = Int(exactly: ctx.composition.sel_start),
        let selectionEnd = Int(exactly: ctx.composition.sel_end),
        let cursor = Int(exactly: ctx.composition.cursor_pos),
        let geometry = LinnetPreeditGeometry.resolve(
          in: preedit,
          selectionStartUTF8Offset: selectionStart,
          selectionEndUTF8Offset: selectionEnd,
          cursorUTF8Offset: cursor)
      else {
        _ = rimeAPI.free_context(&ctx)
        hidePalettes()
        return
      }
      let start = geometry.selectionStart
      let end = geometry.selectionEnd
      let caretPos = geometry.cursor

      if inlineCandidate {
        var candidatePreview = ctx.commit_text_preview.map { String(cString: $0) } ?? ""
        let committedPreviewEndUTF8Offset = candidatePreview.utf8.count
        if inlinePreedit {
          // The selected prefix is shared by preedit and commit preview; keep
          // the untranslated suffix that follows a caret moved into the code.
          if caretPos >= end && caretPos < preedit.endIndex {
            candidatePreview += preedit[caretPos...]
          }
        } else {
          // FIXME: add librime APIs to support preview candidate without remaining code.
        }
        guard let previewGeometry = LinnetPreeditGeometry.resolveCandidatePreview(
          in: candidatePreview,
          selectionStartUTF8Offset: selectionStart,
          cursorUTF8Offset: cursor,
          committedPreviewEndUTF8Offset: committedPreviewEndUTF8Offset)
        else {
          _ = rimeAPI.free_context(&ctx)
          hidePalettes()
          return
        }
        // preedit can contain additional prompt text before start:
        // ^(prompt)[selection]$. The geometry owner validates the shared
        // prefix and resolves fresh indices in the final preview string.
        let start = previewGeometry.selectionStart
        let caretPos = previewGeometry.cursor
        show(
          preedit: candidatePreview,
          selRange: NSRange(
            location: start.utf16Offset(in: candidatePreview),
            length: candidatePreview.utf16.distance(
              from: start, to: candidatePreview.endIndex)),
          caretPos: caretPos.utf16Offset(in: candidatePreview),
          client: updateClient)
      } else {
        if inlinePreedit {
          show(
            preedit: preedit,
            selRange: NSRange(
              location: start.utf16Offset(in: preedit),
              length: preedit.utf16.distance(from: start, to: end)),
            caretPos: caretPos.utf16Offset(in: preedit),
            client: updateClient)
        } else {
          // TRICKY: display a non-empty string to prevent iTerm2 from echoing
          // each character in preedit. note this is a full-shape space U+3000;
          // using half shape characters like "..." will result in an unstable
          // baseline when composing Chinese characters.
          show(
            preedit: preedit.isEmpty ? "" : "　",
            selRange: NSRange(location: 0, length: 0),
            caretPos: 0,
            client: updateClient)
        }
      }

      // Rime owns the active page and candidate order.
      var labels = [String]()
      // swiftlint:disable identifier_name
      if let select_keys = ctx.menu.select_keys {
        labels = String(cString: select_keys).map { String($0) }
      } else if let select_labels = ctx.select_labels {
        let pageSize = Int(ctx.menu.page_size)
        for i in 0..<pageSize {
          labels.append(select_labels[i].map { String(cString: $0) } ?? "")
        }
      }
      // swiftlint:enable identifier_name
      guard let rawCandidateSnapshot = LinnetRimeCandidateSnapshotBuilder.build(
        context: ctx,
        labels: labels)
      else {
        _ = rimeAPI.free_context(&ctx)
        hidePalettes()
        return
      }
      let showTranslation = NSApp.squirrelAppDelegate.activeSettingsDocument?.english.showTranslation ?? true
      let sourceCandidateSnapshot = candidateTranslator.annotate(rawCandidateSnapshot,
        showTranslation: showTranslation,
        region: rimeAPI.get_option(session, "traditionalization") ? .traditionalRegions : .mainland) { [weak self] in
          guard let self, self.activeClient != nil, self.sessionIsCurrent() else { return }
          self.refreshCandidatePresentation()
        }
      bilingualSourceSnapshot = sourceCandidateSnapshot
      let candidateSnapshot = bilingualTranslationMode
        ? projectTranslationCandidates(from: sourceCandidateSnapshot)
        : sourceCandidateSnapshot
      if preedit.isEmpty,
        candidateSnapshot.items.isEmpty,
        !presentsModeTransition {
        _ = rimeAPI.free_context(&ctx)
        NSApp.squirrelAppDelegate.panel?.handlePassiveEmptyUpdate(
          controller: self)
        return
      }
      let selRange = NSRange(location: start.utf16Offset(in: preedit), length: preedit.utf16.distance(from: start, to: end))
      showPanel(
        preedit: inlinePreedit ? "" : preedit,
        selRange: selRange,
        caretPos: caretPos.utf16Offset(in: preedit),
        candidates: candidateSnapshot,
        client: updateClient)
      _ = rimeAPI.free_context(&ctx)
    } else {
      hidePalettes()
    }
  }

  func commit(string: String, to targetClient: IMKTextInput?) {
    guard let targetClient else { return }
    let forceMarkedText =
      sessionIsCurrent() &&
      rimeAPI.get_option(session, "force_marked_text_for_direct_commit")
    let beginsMarkedText = forceMarkedText && preedit.isEmpty && !string.isEmpty
    preedit = ""
    caretPos = 0
    selRange = NSRange(location: 0, length: 0)

    // Some NSTextInputClient implementations accept a direct Rime commit only
    // after a marked-text phase. This is the upstream Squirrel opt-in path;
    // ordinary clients keep the standard direct insert.
    if beginsMarkedText {
      let markedText = NSMutableAttributedString(string: string)
      targetClient.setMarkedText(
        markedText,
        selectionRange: NSRange(location: markedText.length, length: 0),
        replacementRange: .empty
      )
    }

    targetClient.insertText(string, replacementRange: .empty)
  }

  private func show(
    preedit: String,
    selRange: NSRange,
    caretPos: Int,
    client expectedClient: IMKTextInput
  ) {
    if self.preedit == preedit && self.caretPos == caretPos && self.selRange == selRange {
      return
    }

    self.preedit = preedit
    self.caretPos = caretPos
    self.selRange = selRange

    let start = selRange.location
    let attrString = NSMutableAttributedString(string: preedit)
    if start > 0 {
      let attrs = mark(
        forStyle: kTSMHiliteConvertedText,
        at: NSRange(location: 0, length: start)
      ) as? [NSAttributedString.Key: Any] ?? [:]
      attrString.setAttributes(attrs, range: NSRange(location: 0, length: start))
    }
    let remainingRange = NSRange(location: start, length: preedit.utf16.count - start)
    let attrs = mark(
      forStyle: kTSMHiliteSelectedRawText,
      at: remainingRange
    ) as? [NSAttributedString.Key: Any] ?? [:]
    attrString.setAttributes(attrs, range: remainingRange)
    expectedClient.setMarkedText(
      attrString,
      selectionRange: NSRange(location: caretPos, length: 0),
      replacementRange: .empty)
  }

  private func showPanel(
    preedit: String,
    selRange: NSRange,
    caretPos: Int,
    candidates: CandidateSnapshot,
    client expectedClient: IMKTextInput
  ) {
    var inputPos = NSRect()
    expectedClient.attributes(forCharacterIndex: 0, lineHeightRectangle: &inputPos)
    if let panel = NSApp.squirrelAppDelegate.panel {
      panel.bind(controller: self)
      guard panel.inputController === self else { return }
      panel.updateAppearance(client: expectedClient as? NSObjectProtocol)
      panel.updatePosition(inputPos)
      _ = panel.update(
        preedit: preedit,
        selRange: selRange,
        caretPos: caretPos,
        candidates: candidates,
        highlighted: candidates.highlightedItemIndex,
        update: true,
        controller: self)
    }
  }
}
