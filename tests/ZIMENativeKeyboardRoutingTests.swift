import AppKit
import Carbon

// Only the IMK client and Rime side effects are fixtures. The complete native
// keyboard extension and Apple's real layout/composer are compiled unchanged.
typealias IMKTextInput = NativeKeyboardClientFixture
final class NativeKeyboardClientFixture {
  var committed = ""
  var marked = ""
  func setMarkedText(_ text: Any, selectionRange: NSRange, replacementRange: NSRange) {
    marked = (text as! NSAttributedString).string
  }
}
extension NSRange { static let empty = NSRange(location: NSNotFound, length: 0) }

final class SquirrelInputController {
  var nativeKeyboardComposer: SquirrelNativeKeyboardComposer?
  var nativeKeyboardLayoutName: String? = "com.apple.keylayout.ABC"
  var activeClient: IMKTextInput? = .init()
  var consumedOptionKeys = Set<UInt32>()
  var observedKeys: [(UInt32, UInt32)] = []
  var updates = 0
  func processKey(_ keycode: UInt32, modifiers: UInt32) -> Bool {
    observedKeys.append((keycode, modifiers))
    return modifiers & kAltMask.rawValue != 0 && consumedOptionKeys.contains(keycode)
  }
  func rimeUpdate() { updates += 1 }
  func commit(string: String, to client: IMKTextInput?) {
    client?.committed += string
    client?.marked = ""
  }
}

@main struct ZIMENativeKeyboardRoutingTests {
  static func main() {
    func event(_ code: Int, flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: 0, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: UInt16(code))!
    }
    func prefix() -> SquirrelInputController {
      let owner = SquirrelInputController()
      precondition(owner.beginNativeKeyboardComposition(event(kVK_ANSI_E, flags: [.option])))
      precondition(owner.nativeKeyboardComposer?.isComposing == true && owner.activeClient?.marked == "´")
      return owner
    }
    func route(_ owner: SquirrelInputController, _ event: NSEvent, key: Int32) -> Bool? {
      owner.handleNativeKeyboardEvent(event, input: (UInt32(key), false))
    }

    let accented = prefix()
    precondition(route(accented, event(kVK_ANSI_E), key: XK_e) == true)
    precondition(accented.activeClient?.committed == "é" && accented.activeClient?.marked == "")
    precondition(accented.observedKeys.first?.0 == UInt32(XK_VoidSymbol),
      "native completion did not retire Rime's pending Shift tap")
    precondition(route(accented, event(kVK_ANSI_E, repeatKey: true), key: XK_e) == true)
    precondition(accented.activeClient?.committed == "éé")
    precondition(route(accented, event(kVK_ANSI_E), key: XK_e) == nil)
    precondition(accented.nativeKeyboardComposer == nil, "completed accent leaked into ordinary input")

    let multi = prefix()
    precondition(route(multi, event(kVK_ANSI_X), key: XK_x) == true)
    precondition(multi.activeClient?.committed == "´x", "unsupported combination was truncated")
    let space = prefix()
    precondition(route(space, event(kVK_Space), key: XK_space) == true)
    precondition(space.activeClient?.committed == "´", "Space selected a candidate instead of ending the accent")

    for (physical, code) in [(kVK_Escape, XK_Escape), (kVK_Delete, XK_BackSpace), (kVK_ForwardDelete, XK_Delete)] {
      let cancelled = prefix()
      precondition(route(cancelled, event(physical), key: code) == true)
      precondition(cancelled.nativeKeyboardComposer == nil && cancelled.activeClient?.marked == "")
      precondition(cancelled.activeClient?.committed == "", "cancellation inserted an accent")
    }
    for (physical, code) in [(kVK_Return, XK_Return), (kVK_Tab, XK_Tab), (kVK_LeftArrow, XK_Left)] {
      let navigation = prefix()
      precondition(route(navigation, event(physical), key: code) == false)
      precondition(navigation.activeClient?.committed == "´" && navigation.nativeKeyboardComposer == nil,
        "navigation lost the pending accent or swallowed the host key")
    }
    for flags: NSEvent.ModifierFlags in [[.command], [.control]] {
      let shortcut = prefix()
      precondition(route(shortcut, event(kVK_ANSI_A, flags: flags), key: XK_a) == nil)
      precondition(shortcut.activeClient?.committed == "´" && shortcut.observedKeys.isEmpty,
        "Command/Control was consumed by the native composer")
    }
    let option = prefix()
    option.consumedOptionKeys.insert(UInt32(XK_b))
    precondition(route(option, event(kVK_ANSI_B, flags: [.option]), key: XK_b) == true)
    precondition(option.activeClient?.committed == "´" && option.updates == 1)
    precondition(option.observedKeys.first?.0 == UInt32(XK_b), "Rime Option shortcut lost priority")

    let oldClient = prefix()
    let target = oldClient.activeClient!
    oldClient.activeClient = nil
    oldClient.finishNativeKeyboardComposition(to: target)
    oldClient.finishNativeKeyboardComposition(to: target)
    precondition(target.committed == "´", "deactivation lost or duplicated the old client's accent")
    let missing = SquirrelInputController()
    missing.nativeKeyboardLayoutName = "invalid.test.keyboard-layout"
    precondition(!missing.beginNativeKeyboardComposition(event(kVK_ANSI_E, flags: [.option])))
    precondition(missing.nativeKeyboardComposer == nil && missing.activeClient?.committed == "")
    print("ZIMENativeKeyboardRoutingTests: PASS")
  }
}
