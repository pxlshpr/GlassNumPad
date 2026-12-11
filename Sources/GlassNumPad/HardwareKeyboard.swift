import SwiftUI
import UIKit
import GameController

// MARK: - A hardware keyboard drives the pad (NutriKit #4390)
//
// An iPad (or an iPhone) with a keyboard attached types into the pad as its keys do: digits,
// the decimal point, the fraction, ⌫, C, the calculator's operators, and Return for the action
// key. The presses are read by a plain UIView that takes first responder as the pad appears
// (`KeyCatcher`). It is NOT a text field: it conforms to no text input protocol, so it never
// raises the on-screen keyboard or QuickType (NutriKit's food search learned that a hidden field
// handing the keyboard on breaks QuickType).
//
// It takes first responder when a hardware keyboard is connected (`GCKeyboard.coalesced`), even
// from a text field still holding it under the pad (food search's field, on an iPad with a
// keyboard); with no keyboard connected it takes it only when no text input holds it, so a phone
// never loses an on-screen keyboard to the pad.

/// What a key press stands for, on the pad's own keys. Used to show the press on the key it
/// stands for.
enum PadKey: Hashable {
    case digit(Int)
    /// The right column, top to bottom: ⌫ / C / . on the numpad, × / − / + in the calculator.
    case right(Int)
    case fraction
    /// The calculator's period, beside the 0.
    case period
    /// ⁺∕₋ on the numpad, = in the calculator.
    case sign
    case action
    /// The calculator's operator row: ⌫, C, ÷.
    case opDelete, opClear, opDivide
}

/// What a press asks of the pad, read from the key alone (the pad decides what it means in its
/// current mode).
enum PadKeyInput: Equatable {
    case digit(Int)
    case decimal
    case slash
    case plus, minus, times
    case equals
    case backspace
    case clear
    case enter
    case tab(backward: Bool)

    init?(_ key: UIKey) {
        // Leave the app's and the system's shortcuts alone.
        let blocking: UIKeyModifierFlags = [.command, .control, .alternate]
        guard key.modifierFlags.intersection(blocking).isEmpty else { return nil }
        switch key.keyCode {
        case .keyboardDeleteOrBackspace: self = .backspace; return
        case .keyboardDeleteForward, .keyboardEscape, .keypadNumLock: self = .clear; return
        case .keyboardReturnOrEnter, .keypadEnter, .keyboardReturn: self = .enter; return
        case .keyboardTab: self = .tab(backward: key.modifierFlags.contains(.shift)); return
        default: break
        }
        let chars = key.characters
        guard chars.count == 1, let c = chars.first else { return nil }
        if let d = c.wholeNumberValue, c.isASCII { self = .digit(d); return }
        switch c {
        case ".", ",": self = .decimal
        case "/", "÷": self = .slash
        case "+": self = .plus
        case "-", "−": self = .minus
        case "*", "x", "X", "×": self = .times
        case "=": self = .equals
        default: return nil
        }
    }
}

/// Whether this pad listens to a hardware keyboard. The launch warmer's hidden pad doesn't.
struct GlassNumPadTakesKeyboardKey: EnvironmentKey {
    static let defaultValue = true
}

/// A compound pad's part switch for Tab and Shift-Tab: +1 for the next part, −1 for the previous.
struct GlassNumPadStepFieldKey: EnvironmentKey {
    static let defaultValue: ((Int) -> Void)? = nil
}

public extension EnvironmentValues {
    /// NutriKit #4390 — false keeps the pad off a hardware keyboard (a pad drawn only to warm the
    /// renderer, or one a caller stands beside another pad that should take the keys).
    var glassNumPadTakesKeyboard: Bool {
        get { self[GlassNumPadTakesKeyboardKey.self] }
        set { self[GlassNumPadTakesKeyboardKey.self] = newValue }
    }
}

extension EnvironmentValues {
    var glassNumPadStepField: ((Int) -> Void)? {
        get { self[GlassNumPadStepFieldKey.self] }
        set { self[GlassNumPadStepFieldKey.self] = newValue }
    }
}

// MARK: - The catcher

/// Takes first responder as it lands in a window and hands each press to the pad. `claim` is
/// bumped by the pad when it wants the keys back (the unit picker closing).
struct KeyCatcher: UIViewRepresentable {
    var isEnabled: Bool
    var claim: Int
    /// A press went down: true when the pad used it (the press is then swallowed).
    var onDown: (PadKeyInput) -> Bool
    var onUp: () -> Void

    func makeUIView(context: Context) -> KeyCatcherView {
        let view = KeyCatcherView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: KeyCatcherView, context: Context) {
        view.onDown = onDown
        view.onUp = onUp
        let wasEnabled = view.isEnabled
        view.isEnabled = isEnabled
        if isEnabled, !wasEnabled || view.claim != claim {
            view.claim = claim
            view.claimSoon()
        } else if isEnabled {
            // The pad redrew (a key, a new value): take the keys back if nothing holds them, as
            // after a sheet the pad raised (with a field of its own) has gone. Never from anyone.
            view.claimSoon(onlyIfFree: true)
        } else if view.isFirstResponder {
            view.resignFirstResponder()
        }
        view.claim = claim
    }

    static func dismantleUIView(_ view: KeyCatcherView, coordinator: ()) {
        if view.isFirstResponder { view.resignFirstResponder() }
    }
}

final class KeyCatcherView: UIView {
    var isEnabled = false
    var claim = 0
    var onDown: ((PadKeyInput) -> Bool)?
    var onUp: (() -> Void)?
    /// The presses this view used, so their releases are swallowed too and the rest pass on.
    private var handled: Set<UIPress> = []
    private var keyboardObserver: NSObjectProtocol?

    override var canBecomeFirstResponder: Bool { isEnabled && window != nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            keyboardObserver = keyboardObserver ?? NotificationCenter.default.addObserver(
                forName: .GCKeyboardDidConnect, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.claimSoon() }
            }
            claimSoon()
        } else if let keyboardObserver {
            NotificationCenter.default.removeObserver(keyboardObserver)
            self.keyboardObserver = nil
        }
    }

    deinit {
        if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
    }

    /// Takes first responder on the next turn: a sheet's content lands in its window before the
    /// presentation settles, and a text field the pad was raised from may still be resigning.
    func claimSoon(onlyIfFree: Bool = false) {
        guard isEnabled, window != nil, !isFirstResponder else { return }
        DispatchQueue.main.async { [weak self] in self?.claim(onlyIfFree: onlyIfFree) }
    }

    private func claim(onlyIfFree: Bool) {
        guard isEnabled, window != nil, !isFirstResponder, !isCovered else { return }
        let holder = Self.firstResponder()
        if onlyIfFree, holder != nil { return }
        // With no keyboard attached, a text input holding the keyboard keeps it.
        if GCKeyboard.coalesced == nil, holder is UIKeyInput { return }
        becomeFirstResponder()
    }

    /// Whether something stands over the pad: the view controller it is in has presented
    /// another (a sheet the pad's header opened).
    private var isCovered: Bool {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let controller = next as? UIViewController {
                return controller.presentedViewController != nil
            }
            responder = next
        }
        return false
    }

    /// The first responder now, if any (a field whose keyboard is up, say).
    private static func firstResponder() -> UIResponder? {
        FirstResponderProbe.current = nil
        UIApplication.shared.sendAction(#selector(UIResponder.glassNumPadReportFirstResponder), to: nil, from: nil, for: nil)
        defer { FirstResponderProbe.current = nil }
        return FirstResponderProbe.current
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest: Set<UIPress> = []
        for press in presses {
            if let key = press.key, let input = PadKeyInput(key), onDown?(input) == true {
                handled.insert(press)
            } else {
                rest.insert(press)
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses, with: event) { super.pressesEnded($0, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses, with: event) { super.pressesCancelled($0, with: event) }
    }

    private func release(_ presses: Set<UIPress>, with event: UIPressesEvent?, passOn: (Set<UIPress>) -> Void) {
        let mine = presses.intersection(handled)
        handled.subtract(mine)
        if !mine.isEmpty { onUp?() }
        let rest = presses.subtracting(mine)
        if !rest.isEmpty { passOn(rest) }
    }
}

@MainActor
private enum FirstResponderProbe {
    static weak var current: UIResponder?
}

extension UIResponder {
    @objc fileprivate func glassNumPadReportFirstResponder() {
        MainActor.assumeIsolated { FirstResponderProbe.current = self }
    }
}

// MARK: - The press on the key

extension View {
    /// The key's press as the keyboard makes it: the same dim and give a finger's press shows
    /// (`NumPadPressStyle`).
    func keyboardPressed(_ isDown: Bool) -> some View {
        opacity(isDown ? 0.5 : 1)
            .scaleEffect(isDown ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: isDown)
    }
}
