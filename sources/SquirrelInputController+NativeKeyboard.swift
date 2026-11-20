import Carbon
import InputMethodKit
import OSLog

/// Native text is a fallback after ZIME's configured shortcuts and Rime's
/// Option bindings, never a replacement for their input/selection protocols.
extension SquirrelInputController {
  private static let nativeKeyboardLog = Logger(
    subsystem: "com.zime.inputmethod.ZIME", category: "NativeKeyboard")

  func handleNativeKeyboardEvent(
    _ event: NSEvent, input: (keycode: UInt32, nativeText: Bool)
  ) -> Bool? {
    guard let composer = nativeKeyboardComposer,
      composer.isComposing || event.isARepeat
    else {
      nativeKeyboardComposer = nil
      return nil
    }
    let modifiers = event.modifierFlags
    if !modifiers.isDisjoint(with: [.command, .control]) {
      finishNativeKeyboardComposition(to: activeClient)
      return nil
    }
    let rimeModifiers = SquirrelKeycode.osxModifiersToRime(modifiers: modifiers)
    if modifiers.contains(.option), input.keycode != UInt32(XK_VoidSymbol) {
      if processKey(input.keycode, modifiers: rimeModifiers) {
        finishNativeKeyboardComposition(to: activeClient)
        rimeUpdate()
        return true
      }
    } else {
      _ = processKey(UInt32(XK_VoidSymbol), modifiers: rimeModifiers)
    }
    switch Int32(input.keycode) {
    case XK_Escape, XK_BackSpace, XK_Delete:
      cancelNativeKeyboardComposition()
      return true
    case XK_Return, XK_Tab, XK_Left, XK_Right, XK_Up, XK_Down,
      XK_Home, XK_End, XK_Page_Up, XK_Page_Down:
      finishNativeKeyboardComposition(to: activeClient)
      return false
    default:
      if event.specialKey != nil {
        finishNativeKeyboardComposition(to: activeClient)
        return false
      }
      return consumeNativeKeyboardEvent(event, composer: composer)
    }
  }

  func beginNativeKeyboardComposition(_ event: NSEvent) -> Bool {
    do {
      let composer = try SquirrelNativeKeyboardComposer(keyboardLayoutName: nativeKeyboardLayoutName)
      nativeKeyboardComposer = composer
      return consumeNativeKeyboardEvent(event, composer: composer)
    } catch {
      Self.nativeKeyboardLog.error("Native keyboard layout unavailable")
      return false
    }
  }

  private func consumeNativeKeyboardEvent(
    _ event: NSEvent, composer: SquirrelNativeKeyboardComposer
  ) -> Bool {
    guard let targetClient = activeClient else { return false }
    do {
      let text = try composer.translate(event)
      if !text.isEmpty { commit(string: text, to: targetClient) }
      guard nativeKeyboardComposer === composer else { return true }
      if composer.isComposing {
        let preview = try composer.preview()
        targetClient.setMarkedText(
          NSAttributedString(string: preview),
          selectionRange: NSRange(location: preview.utf16.count, length: 0),
          replacementRange: .empty)
      } else if text.isEmpty {
        cancelNativeKeyboardComposition()
      }
      return true
    } catch {
      Self.nativeKeyboardLog.error("Native keyboard translation failed")
      finishNativeKeyboardComposition(to: targetClient)
      return false
    }
  }

  func finishNativeKeyboardComposition(to targetClient: IMKTextInput?) {
    guard let composer = nativeKeyboardComposer else { return }
    nativeKeyboardComposer = nil
    do {
      let text = try composer.finish()
      if !text.isEmpty { commit(string: text, to: targetClient) }
    } catch {
      Self.nativeKeyboardLog.error("Native keyboard composition could not finish")
    }
  }

  private func cancelNativeKeyboardComposition() {
    nativeKeyboardComposer?.reset()
    nativeKeyboardComposer = nil
    activeClient?.setMarkedText(
      NSAttributedString(string: ""),
      selectionRange: NSRange(location: 0, length: 0), replacementRange: .empty)
  }
}
