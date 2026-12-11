import SwiftUI

public struct GlassNumPad<
    CapsuleLabel: View,
    PickerContent: View,
    ActionContent: View,
    AuxiliaryContent: View,
    Header: View
>: View {

    @Environment(\.colorScheme) private var colorScheme

    @Binding var value: Double
    let configuration: Configuration
    let onAction: () -> Void
    let onAuxiliaryAction: () -> Void

    let capsuleLabel: CapsuleLabel
    let pickerContent: PickerContent
    let actionContent: ActionContent
    let auxiliaryContent: AuxiliaryContent
    let header: Header

    enum Mode: Equatable { case numpad, calculator, picker }

    @State private var mode: Mode = .numpad
    @State private var displayString: String = "0"
    @State private var isSelectAll = true
    @State private var calculator = CalculatorEngine()
    @State private var isCapsuleExpanded = false
    @State private var didApplyInitialMode = false
    /// The value this pad last wrote to the binding from typing. A typed fraction reads "1/4"
    /// while the value is 0.25, so the `onChange(of: value)` resync can't tell the pad's own
    /// write from a caller's by comparing formatted text — it compares against this instead.
    @State private var lastTypedValue: Double?
    /// The field the display was last synced for (`glassNumPadFieldID`).
    @State private var syncedFieldID: AnyHashable?
    @Environment(\.glassNumPadFieldID) private var fieldID
    @Environment(\.glassNumPadPresets) private var presets
    /// NutriKit #4390 — a hardware keyboard types into the pad (`HardwareKeyboard.swift`).
    @Environment(\.glassNumPadTakesKeyboard) private var takesKeyboard
    @Environment(\.glassNumPadStepField) private var stepField
    /// The key a keyboard press stands for, shown pressed while the key is held.
    @State private var keyDown: PadKey?
    @State private var keyDownAt: Date = .distantPast
    /// Bumped to have the key catcher take first responder again.
    @State private var keyClaim = 0

    /// Foreground tint — white on dark, near-black on light.
    private var fg: Color { colorScheme == .dark ? .white : Color(.label) }
    /// Subtle foreground for secondary elements.
    private var fgSoft: Color { fg.opacity(colorScheme == .dark ? 0.7 : 0.5) }
    /// Button fill color.
    private var btnFill: Color { colorScheme == .dark ? .white.opacity(0.08) : Color(.label).opacity(0.06) }
    /// Button border color.
    private var btnBorder: Color { colorScheme == .dark ? .white.opacity(0.1) : Color(.label).opacity(0.08) }

    // MARK: - Sizes

    @Environment(\.glassNumPadAvailableWidth) private var availableWidth
    @Environment(\.glassNumPadAvailableHeight) private var availableHeight
    /// #3276 — the readout beside the keys rather than above them: the pad's own sheet on an
    /// iPhone turned sideways (`wideLayout`).
    @Environment(\.glassNumPadSideBySide) private var sideBySide
    /// #3276 — the box the side-by-side layout was given, measured; the window until then.
    @State private var wideSize: CGSize = .zero
    /// NutriKit #3725 — the caller's row under the keys, and its controls beside the capsule
    /// (`glassNumPadFooter`, `glassNumPadCapsuleAccessories`).
    @Environment(\.glassNumPadFooter) private var footer
    @Environment(\.glassNumPadCapsuleAccessories) private var capsuleAccessories

    private var buttonSize: CGFloat {
        if sideBySide {
            let size = wideSize == .zero ? Configuration.windowBounds.size : wideSize
            return Configuration.wideButtonSize(spacing: configuration.buttonSpacing, size: size)
        }
        return Configuration.computeButtonSize(
            spacing: configuration.buttonSpacing,
            additionalContentHeight: configuration.additionalContentHeight,
            availableWidth: availableWidth,
            availableHeight: availableHeight
        )
    }
    private var gridWidth: CGFloat {
        buttonSize * 4 + configuration.buttonSpacing * 3
    }
    private var headerHeight: CGFloat { buttonSize + 70 }

    private var isCalc: Bool { mode == .calculator }

    /// Whether the capsule's unit can actually be changed. A caller that supplies no
    /// `pickerContent` has exactly one unit, so expanding the capsule would only reveal an
    /// empty picker — derive that structurally rather than making every such caller remember
    /// to pass `unitSelectable: false`. An explicit `unitSelectable: false` still wins.
    private var isUnitSelectable: Bool {
        configuration.unitSelectable && !(PickerContent.self == EmptyView.self)
    }

    // MARK: - Init

    public init(
        value: Binding<Double>,
        configuration: Configuration = .init(),
        @ViewBuilder capsuleLabel: () -> CapsuleLabel,
        @ViewBuilder pickerContent: () -> PickerContent,
        @ViewBuilder actionButton: () -> ActionContent,
        @ViewBuilder auxiliaryButton: () -> AuxiliaryContent,
        @ViewBuilder header: () -> Header,
        onAction: @escaping () -> Void = {},
        onAuxiliaryAction: @escaping () -> Void = {}
    ) {
        self._value = value
        self.configuration = configuration
        self.capsuleLabel = capsuleLabel()
        self.pickerContent = pickerContent()
        self.actionContent = actionButton()
        self.auxiliaryContent = auxiliaryButton()
        self.header = header()
        self.onAction = onAction
        self.onAuxiliaryAction = onAuxiliaryAction
    }

    // MARK: - Body

    public var body: some View {
        let _ = GlassNumPadDebug.event("pad.body evaluated")
        return Group {
            if sideBySide {
                wideLayout
            } else {
                stackedLayout
            }
        }
        .background {
            KeyCatcher(
                isEnabled: takesKeyboard,
                claim: keyClaim,
                onDown: handleKey,
                onUp: releaseKey
            )
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .onAppear { syncedFieldID = fieldID }
        .onAppear {
            GlassNumPadDebug.event("pad.onAppear")
            // Initial sync — bypass any inherited animation context (e.g. the sheet's
            // present spring) so the readout snaps to its starting value instead of
            // sliding via numericText.
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                displayString = CalculatorEngine.format(value)
                isSelectAll = true
                lastTypedValue = nil
            }
            // Honor configuration.startsInPicker on first appearance — the
            // capsule expansion drives the mode change via the existing
            // onChange handler.
            // Skipped when the unit isn't selectable — opening picker mode with no
            // pickerContent would present an empty scroll view with no way back.
            if configuration.startsInPicker, isUnitSelectable, !didApplyInitialMode {
                didApplyInitialMode = true
                isCapsuleExpanded = true
            }
        }
        .onChange(of: fieldID) { _, _ in switchFieldIfNeeded() }
        .onChange(of: value) { _, newValue in
            // A field switch (compound pads) arrives as a value change too;
            // whichever handler runs first animates it, the other finds it done.
            if fieldID != syncedFieldID { switchFieldIfNeeded(); return }
            // External value change (e.g. caller opened the pad on a different
            // item): resync the display AND drop the user back to the standard
            // numpad, so a re-presentation that left the pad in calculator
            // mode opens at the numpad with the new value. Silenced so the
            // readout snaps and the mode swap doesn't slide through. Internal
            // typing produces a `value` that already matches the formatted
            // display, so this branch is skipped for internal edits and their
            // animations (NumberDisplay's contentTransition) still apply.
            // The pad's own write (a typed "1/4" is 0.25): consume it once and keep the text.
            // Anything else is the caller's, and clears it so a later change can't match it.
            if let typed = lastTypedValue, newValue == typed { lastTypedValue = nil; return }
            lastTypedValue = nil
            let formatted = CalculatorEngine.format(newValue)
            if formatted != displayString {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    displayString = formatted
                    isSelectAll = true
                    mode = .numpad
                    isCapsuleExpanded = false
                }
            }
        }
        .onChange(of: isCapsuleExpanded) { _, expanded in
            withAnimation(.interactiveSpring(duration: 0.35)) {
                mode = expanded ? .picker : .numpad
            }
            // The picker may hold a field of its own: take the keys back as it closes.
            if !expanded { keyClaim += 1 }
        }
        .onDisappear {
            // value isn't synced from the calculator during in-progress
            // expressions, so a swipe-dismiss while in calc mode leaves the
            // binding unchanged — onChange(of: value) won't fire on the next
            // present, and the stale mode + truncated expression would leak
            // through. Drop calc mode and clear the engine here so the next
            // present always lands at a clean numpad with the binding's value.
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                mode = .numpad
                isCapsuleExpanded = false
                calculator = CalculatorEngine()
            }
        }
    }

    /// The pad as it has always stood: the caller's header, the readout zone, then the keys,
    /// one column.
    private var stackedLayout: some View {
        VStack(spacing: 0) {
            if !(Header.self == EmptyView.self) {
                // Constrain the header to the digit-grid width so callers can
                // style a container (e.g. rounded material rect) that visually
                // aligns with the keypad button columns.
                header
                    .frame(width: gridWidth)
                    .padding(.bottom, 8)
            }

            headerZone
                .frame(height: headerHeight)
                .clipped()
                .padding(.horizontal, 20)

            Spacer().frame(height: configuration.buttonSpacing)

            if mode == .picker {
                // NutriKit #3776 — with nothing under it, the list runs past the pad's foot to the
                // sheet's bottom edge (the pad's bottom padding and the home indicator's band) and
                // scrolls its last row clear of that edge: framed at the keys' height, it was cut
                // off mid-chip with that band standing empty under it. The overhang is drawn, not
                // laid out, so the sheet's height is the keys' as before. Not for a pad a caller
                // lays out inside its own view (`availableHeight`, the Duo's), whose foot is not
                // the sheet's.
                let overhang = footer == nil && availableHeight == nil
                    ? 10 + Configuration.windowBottomInset : 0
                ScrollView {
                    pickerContent
                        .environment(\.dismissGlassNumPadPicker, {
                            withAnimation(.interactiveSpring(duration: 0.35)) {
                                isCapsuleExpanded = false
                            }
                        })
                        .padding(.top, 4)
                        .padding(.horizontal, 20)
                }
                .scrollBounceBehavior(.basedOnSize)
                .contentMargins(.bottom, overhang + 16, for: .scrollContent)
                .frame(height: buttonSize * 4 + configuration.buttonSpacing * 3 + overhang)
                .padding(.bottom, -overhang)
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .bottom).combined(with: .opacity)
                ))
            } else {
                digitAndBottomRows
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .bottom).combined(with: .opacity)
                    ))
            }

            // NutriKit #3725 — under the keys, or under the picker that stands in their place,
            // so the row never moves as the capsule opens and closes.
            if let footer {
                Spacer().frame(height: configuration.buttonSpacing)
                footer
                    .frame(width: gridWidth)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Side by side (#3276)

    /// The pad on an iPhone turned sideways, in its own sheet (`glassNumPadSideBySide`): the
    /// window is ~400 pt tall, and the stacked pad wanted 388 at its smallest keys before the
    /// caller's header — it stood clipped top and bottom. Two columns of the key grid's width
    /// instead, centred: the caller's header, the number and the unit capsule (or the
    /// calculator's operator row) leading; the keys (or the unit picker) trailing. The leading
    /// column is exactly as tall as the key grid, the header at its top and the readout centred
    /// in the rest, so the two columns read as one block. The keys are sized to the box
    /// (`Configuration.wideButtonSize`): four rows in its height, a grid in each half of its
    /// width — 76 on a Pro, ~70 on a mini.
    private var wideLayout: some View {
        GeometryReader { proxy in
            let s = configuration.buttonSpacing
            let sz = buttonSize
            let grid = sz * 4 + s * 3
            HStack(alignment: .bottom, spacing: Configuration.wideGap) {
                VStack(spacing: 0) {
                    if !(Header.self == EmptyView.self) {
                        header
                            .frame(width: grid)
                            .padding(.bottom, 8)
                    }
                    wideReadout
                        .frame(maxHeight: .infinity)
                        .clipped()
                    // NutriKit #3725 — the caller's row, at the foot of this column: the keys
                    // already take the sheet's height.
                    if let footer {
                        footer
                            .frame(width: grid)
                            .padding(.top, s)
                    }
                }
                .frame(width: grid, height: grid)

                Group {
                    if mode == .picker {
                        ScrollView {
                            pickerContent
                                .environment(\.dismissGlassNumPadPicker, {
                                    withAnimation(.interactiveSpring(duration: 0.35)) {
                                        isCapsuleExpanded = false
                                    }
                                })
                                .padding(.top, 4)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .bottom).combined(with: .opacity)
                        ))
                    } else {
                        digitAndBottomRows
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .bottom).combined(with: .opacity)
                            ))
                    }
                }
                .frame(width: grid, height: grid)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                guard size.width > 0, size.height > 0 else { return }
                wideSize = size
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    /// The readout for the side-by-side layout: the number at its natural height over the
    /// capsule (or the operator row), centred in what the leading column has under the header —
    /// not stretched to fill it, as `headerZone` stretches into its fixed band.
    private var wideReadout: some View {
        VStack(spacing: 10) {
            NumberDisplay(text: currentDisplay, isCalculatorMode: isCalc, suffix: configuration.displaySuffix)
            if isCalc {
                operatorRow.frame(height: buttonSize)
            } else if let presets, !presets.items.isEmpty {
                PresetStrip(presets: presets, onTap: selectPreset)
            } else if configuration.showCapsule, !(CapsuleLabel.self == EmptyView.self) {
                capsuleRow
            }
        }
        .animation(.interactiveSpring(duration: 0.35), value: mode)
    }

    private var currentDisplay: String {
        isCalc ? calculator.expression : displayString
    }

    /// The caller moved the pad to another field: show that field's value with
    /// the number transition, back on the numpad, with the next key replacing it.
    private func switchFieldIfNeeded() {
        guard fieldID != syncedFieldID else { return }
        syncedFieldID = fieldID
        lastTypedValue = nil
        withAnimation(.snappy(duration: 0.3)) {
            displayString = CalculatorEngine.format(value)
            isSelectAll = true
            mode = .numpad
            isCapsuleExpanded = false
        }
    }

    // MARK: - Header zone (fixed height)

    private var headerZone: some View {
        VStack(spacing: 0) {
            NumberDisplay(text: currentDisplay, isCalculatorMode: isCalc, suffix: configuration.displaySuffix)
                .frame(maxHeight: .infinity)

            if isCalc {
                Spacer().frame(height: 10)
                operatorRow.frame(height: buttonSize)
            } else if let presets, !presets.items.isEmpty {
                PresetStrip(presets: presets, onTap: selectPreset)
            } else if configuration.showCapsule, !(CapsuleLabel.self == EmptyView.self) {
                capsuleRow
            }
        }
        .animation(.interactiveSpring(duration: 0.35), value: mode)
    }

    /// The unit capsule, and the caller's controls either side of it when it has any
    /// (NutriKit #3725): those stand at the key grid's edges, each side the same width so the
    /// capsule stays centred, and a capsule too long for the middle cuts its label to one line.
    @ViewBuilder
    private var capsuleRow: some View {
        let capsule = CapsuleBar(
            isExpanded: $isCapsuleExpanded,
            accentColor: configuration.accentColor,
            isSelectable: isUnitSelectable,
            label: { capsuleLabel }
        )
        if let capsuleAccessories {
            HStack(spacing: 8) {
                capsuleAccessories.leading
                    .frame(width: capsuleAccessories.width)
                capsule
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                capsuleAccessories.trailing
                    .frame(width: capsuleAccessories.width)
            }
            .frame(width: gridWidth)
        } else {
            capsule
        }
    }

    // MARK: - Operator row (slides in from top)

    private var operatorRow: some View {
        let s = configuration.buttonSpacing
        let sz = buttonSize
        let cr = configuration.buttonCornerRadius
        return HStack(spacing: s) {
            // ⌫ — smaller icon (22pt)
            Button { calcDelete() } label: {
                Image(systemName: "delete.backward")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(standardBg(cr))
            }
            .buttonStyle(NumPadPressStyle())
            .keyboardPressed(keyDown == .opDelete)
            .frame(width: sz * 2 + s, height: sz)

            // C — smaller font (24pt)
            Button { calcClear() } label: {
                Text("C")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(configuration.clearColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(standardBg(cr))
            }
            .buttonStyle(NumPadPressStyle())
            .keyboardPressed(keyDown == .opClear)
            .frame(width: sz, height: sz)

            // ÷ — smaller icon (22pt)
            Button { calcOp(.divide) } label: {
                Image(systemName: "divide")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(configuration.accentColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(standardBg(cr))
            }
            .buttonStyle(NumPadPressStyle())
            .keyboardPressed(keyDown == .opDivide)
            .frame(width: sz, height: sz)
        }
        .frame(width: gridWidth)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Digit rows + bottom (always same Y)

    private var digitAndBottomRows: some View {
        let s = configuration.buttonSpacing
        let sz = buttonSize
        return VStack(spacing: s) {
            HStack(spacing: s) { digit(7, sz); digit(8, sz); digit(9, sz); rightButton(row: 0, size: sz) }
            HStack(spacing: s) { digit(4, sz); digit(5, sz); digit(6, sz); rightButton(row: 1, size: sz) }
            HStack(spacing: s) { digit(1, sz); digit(2, sz); digit(3, sz); rightButton(row: 2, size: sz) }
            bottomRow
        }
        .frame(width: gridWidth)
    }

    // MARK: - Right column: persistent background, content cross-fades

    private func rightButton(row: Int, size: CGFloat) -> some View {
        let cr = configuration.buttonCornerRadius

        return Button {
            rightButtonAction(row: row)
        } label: {
            ZStack {
                // Numpad labels
                Group {
                    switch row {
                    case 0:
                        Image(systemName: "delete.backward")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(fg)
                    case 1:
                        Text("C")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .foregroundStyle(configuration.clearColor)
                    default:
                        Text(".")
                            .font(.system(size: 30, weight: .medium, design: .rounded))
                            .foregroundStyle(fg)
                    }
                }
                .opacity(isCalc ? 0 : 1)

                // Calculator labels
                Group {
                    switch row {
                    case 0:
                        Image(systemName: "multiply")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(configuration.accentColor)
                    case 1:
                        Image(systemName: "minus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(configuration.accentColor)
                    default:
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(configuration.accentColor)
                    }
                }
                .opacity(isCalc ? 1 : 0)
            }
            .frame(width: size, height: size)
            .background(standardBg(cr))
        }
        .buttonStyle(NumPadPressStyle())
        .keyboardPressed(keyDown == .right(row))
        .animation(.easeInOut(duration: 0.3), value: mode)
    }

    private func rightButtonAction(row: Int) {
        if isCalc {
            switch row {
            case 0:  calcOp(.multiply)
            case 1:  calcOp(.subtract)
            default: calcOp(.add)
            }
        } else {
            switch row {
            case 0:  deleteAction()
            case 1:  clearAction()
            default: decimalAction()
            }
        }
    }

    // MARK: - Bottom row: 0 width animates, content cross-fades

    private var bottomRow: some View {
        let s = configuration.buttonSpacing
        let sz = buttonSize
        let cr = configuration.buttonCornerRadius

        // Whether the slot(s) between `0` and the action button are occupied.
        // - showsCalculator → +/− toggle (or = in calc mode)
        // - non-empty AuxiliaryContent (and not switched off) → caller-provided button;
        //   with the calculator ALSO on, both render and `0` narrows to a single cell
        //   (the aux button occupies the cell the period takes over in calc mode)
        // - Neither → slot collapses; `0` widens to fill it
        let hasAux = !(AuxiliaryContent.self == EmptyView.self) && configuration.showsAuxiliaryButton
        let showsAuxSlot = configuration.showsCalculator || hasAux

        // 0 button width:
        // - calc mode: single (period appears in the slot to its right)
        // - calculator AND aux button: single (both slots are occupied)
        // - one of calculator / aux button: double-wide
        // - neither: triple-wide (fills the missing slot)
        //
        // The fraction key (`showsFractionKey`, numpad mode only) takes one more cell from
        // `0`, at the far left — never when the calculator and the aux button already share
        // the row, where `0` has only its one cell left.
        let showsFraction = configuration.showsFractionKey && !isCalc
            && !(configuration.showsCalculator && hasAux)
        let zeroCells: Int = (isCalc || (configuration.showsCalculator && hasAux))
            ? 1
            : (showsAuxSlot ? 2 : 3) - (showsFraction ? 1 : 0)
        let zeroWidth: CGFloat = sz * CGFloat(zeroCells) + s * CGFloat(zeroCells - 1)

        return HStack(spacing: s) {
            // ── Fraction key: far left, leaves as the calculator's period arrives ──
            if showsFraction {
                btn(.standard, sz, action: { fractionAction() }) {
                    Text("/")
                        .font(.system(size: 30, weight: .medium, design: .rounded))
                        .foregroundStyle(fg)
                }
                .keyboardPressed(keyDown == .fraction)
                .transition(.asymmetric(
                    insertion: .push(from: .leading),
                    removal: .push(from: .trailing)
                ))
            }

            // ── 0 button: width animates between single, double, triple ──
            Button { handleDigit(0) } label: {
                Text("0")
                    .font(.system(size: 30, weight: .medium, design: .rounded))
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(standardBg(cr))
            }
            .buttonStyle(NumPadPressStyle())
            .keyboardPressed(keyDown == .digit(0))
            .frame(width: zeroWidth, height: sz)

            // ── Period: slides in from behind the 0 ──
            if isCalc {
                btn(.standard, sz, action: { calcDecimal() }) { Text(".") }
                    .keyboardPressed(keyDown == .period)
                    .transition(.asymmetric(
                        insertion: .push(from: .leading),
                        removal: .push(from: .trailing)
                    ))
            }

            // ── Aux slot(s): caller-provided button (numpad mode only — its cell is the
            //    period's in calc mode), then the +/− toggle (= in calc mode) ──
            if showsAuxSlot {
                if hasAux, !isCalc {
                    Button {
                        onAuxiliaryAction()
                    } label: {
                        auxiliaryContent
                            .frame(width: sz, height: sz)
                            .background(standardBg(cr))
                    }
                    .buttonStyle(NumPadPressStyle())
                    .transition(.asymmetric(
                        insertion: .push(from: .leading),
                        removal: .push(from: .trailing)
                    ))
                }
                if configuration.showsCalculator {
                    Button {
                        if isCalc { exitCalculatorMode() } else { enterCalculatorMode() }
                    } label: {
                        ZStack {
                            Image(systemName: "plus.forwardslash.minus")
                                .font(.system(size: 22, weight: .medium))
                                .opacity(isCalc ? 0 : 1)
                            Image(systemName: "equal")
                                .font(.system(size: 22, weight: .medium))
                                .opacity(isCalc ? 1 : 0)
                        }
                        .foregroundStyle(fg)
                        .frame(width: sz, height: sz)
                        .background(standardBg(cr))
                    }
                    .buttonStyle(NumPadPressStyle())
                    .keyboardPressed(keyDown == .sign)
                }
            }

            // ── Action or =: persistent button, content cross-fades ──
            actionOrEquals(sz, cr)
        }
        .animation(.interactiveSpring(duration: 0.35), value: mode)
    }

    @ViewBuilder
    private func actionOrEquals(_ sz: CGFloat, _ cr: CGFloat) -> some View {
        let isProminent = configuration.actionButtonStyle == .prominent
        let isDashed = configuration.actionButtonStyle == .dashed

        Button {
            // In calc mode, auto-evaluate any pending expression and return to
            // numpad mode so the caller sees the final value. The aux-slot "="
            // is the explicit evaluate-and-stay path; this path commits.
            if isCalc { exitCalculatorMode() }
            onAction()
        } label: {
            actionContent
                .font(.system(size: 30, weight: .medium, design: .rounded))
                .foregroundStyle(isProminent ? .white : (isDashed ? fg.opacity(0.4) : fg))
                .frame(width: sz, height: sz)
                .background(
                    ZStack {
                        standardBg(cr)
                            .opacity(!isProminent && !isDashed ? 1 : 0)
                        RoundedRectangle(cornerRadius: cr, style: .continuous)
                            .fill(configuration.accentColor.gradient)
                            .overlay(
                                RoundedRectangle(cornerRadius: cr, style: .continuous)
                                    .strokeBorder(fg.opacity(0.12), lineWidth: 1)
                            )
                            .opacity(isProminent ? 1 : 0)
                        RoundedRectangle(cornerRadius: cr, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                            .foregroundStyle(fg.opacity(0.2))
                            .opacity(isDashed ? 1 : 0)
                    }
                )
        }
        .buttonStyle(NumPadPressStyle(isAction: true))
        .keyboardPressed(keyDown == .action)
    }

    // MARK: - Shared button background

    private func standardBg(_ cr: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cr, style: .continuous)
            .fillOnKeyBacking(btnFill, colorScheme)
            .overlay(
                RoundedRectangle(cornerRadius: cr, style: .continuous)
                    .strokeBorder(btnBorder, lineWidth: 1)
            )
    }

    // MARK: - Button helpers

    private func btn<L: View>(
        _ kind: ButtonKind, _ size: CGFloat,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> L
    ) -> some View {
        NumPadButtonView(
            kind: kind, accentColor: configuration.accentColor,
            clearColor: configuration.clearColor,
            cornerRadius: configuration.buttonCornerRadius,
            action: action, label: label
        ).frame(width: size, height: size)
    }

    private func btn<L: View>(
        _ kind: ButtonKind, _ size: CGSize,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> L
    ) -> some View {
        NumPadButtonView(
            kind: kind, accentColor: configuration.accentColor,
            clearColor: configuration.clearColor,
            cornerRadius: configuration.buttonCornerRadius,
            action: action, label: label
        ).frame(width: size.width, height: size.height)
    }

    private func digit(_ d: Int, _ size: CGFloat) -> some View {
        btn(.standard, size, action: { handleDigit(d) }) { Text("\(d)") }
            .keyboardPressed(keyDown == .digit(d))
    }

    private func handleDigit(_ d: Int) {
        if isCalc { calculator.inputDigit(d) } else { digitInput(d) }
    }

    // MARK: - Numpad actions

    private func digitInput(_ digit: Int) {
        if isSelectAll {
            displayString = digit == 0 ? "0" : "\(digit)"
            isSelectAll = false
        } else if displayString == "0" {
            if digit != 0 { displayString = "\(digit)" }
        } else {
            guard CalculatorEngine.digitCount(in: displayString) < configuration.maxDigitCount else { return }
            displayString += "\(digit)"
        }
        syncValue()
    }

    private func decimalAction() {
        if isSelectAll { displayString = "0."; isSelectAll = false }
        else if !displayString.contains("."), !displayString.contains("/") { displayString += "." }
    }

    /// `/` after a whole-number numerator starts the denominator: "1/4" → 0.25. Ignored on
    /// a fresh or zero readout (nothing to divide), after a decimal point, or a second time.
    private func fractionAction() {
        guard !isSelectAll, displayString != "0",
              !displayString.contains("/"), !displayString.contains("."),
              !displayString.hasSuffix(".")
        else { return }
        displayString += "/"
        syncValue()
    }

    private func deleteAction() {
        // Backspace removes the last digit even when the field is in
        // select-all (initial-presentation) state — the previous behavior of
        // wiping to "0" surprised users who expected a single-digit delete.
        if displayString.count > 1 { displayString.removeLast() }
        else { displayString = "0" }
        isSelectAll = false
        syncValue()
    }

    private func clearAction() {
        displayString = "0"; isSelectAll = true; syncValue()
    }

    /// A preset tap shows its value first, rolling in as if it had been typed,
    /// and only then hands it on. Callers usually close the pad in `onSelect`,
    /// and before this the sheet went down still showing the old value.
    /// A compound pad's inner pad skips the first step (`appliesToPad`).
    private func selectPreset(_ preset: GlassNumPadPreset) {
        if presets?.appliesToPad ?? true {
            displayString = CalculatorEngine.format(preset.value)
            isSelectAll = true
            syncValue()
        }
        presets?.onSelect(preset)
    }

    private func syncValue() {
        let typed = Self.parse(displayString)
        lastTypedValue = typed
        value = typed
    }

    /// The readout as a number: a decimal ("2.5"), or a fraction ("1/4" → 0.25). A fraction
    /// still being typed counts as its numerator ("1/" → 1), and so does a zero denominator.
    static func parse(_ text: String) -> Double {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return Double(text) ?? 0 }
        let numerator = Double(parts[0]) ?? 0
        guard let denominator = Double(parts[1]), denominator != 0 else { return numerator }
        return numerator / denominator
    }

    // MARK: - Hardware keyboard (NutriKit #4390)

    /// The fraction key stands on the numpad (`bottomRow`'s rule).
    private var fractionKeyStands: Bool {
        let hasAux = !(AuxiliaryContent.self == EmptyView.self) && configuration.showsAuxiliaryButton
        return configuration.showsFractionKey && !(configuration.showsCalculator && hasAux)
    }

    /// A key went down on a hardware keyboard: does what the pad's own key for it does, and shows
    /// that key pressed. False passes the press on (a key the pad has no key for in this mode).
    private func handleKey(_ input: PadKeyInput) -> Bool {
        if case .tab(let backward) = input {
            guard let stepField else { return false }
            stepField(backward ? -1 : 1)
            return true
        }
        if mode == .picker {
            // The unit picker: Return or Escape closes it, back to the keys.
            guard input == .enter || input == .clear else { return false }
            withAnimation(.interactiveSpring(duration: 0.35)) { isCapsuleExpanded = false }
            return true
        }
        let hasAction = !(ActionContent.self == EmptyView.self)
        if isCalc {
            switch input {
            case .digit(let d): return press(.digit(d)) { calculator.inputDigit(d) }
            case .decimal: return press(.period) { calcDecimal() }
            case .slash: return press(.opDivide) { calcOp(.divide) }
            case .plus: return press(.right(2)) { calcOp(.add) }
            case .minus: return press(.right(1)) { calcOp(.subtract) }
            case .times: return press(.right(0)) { calcOp(.multiply) }
            case .equals: return press(.sign) { exitCalculatorMode() }
            case .backspace: return press(.opDelete) { calcDelete() }
            case .clear: return press(.opClear) { calcClear() }
            case .enter:
                guard hasAction else { return press(.sign) { exitCalculatorMode() } }
                return press(.action) { exitCalculatorMode(); onAction() }
            case .tab: return false
            }
        }
        switch input {
        case .digit(let d): return press(.digit(d)) { digitInput(d) }
        case .decimal: return press(.right(2)) { decimalAction() }
        case .slash:
            guard fractionKeyStands else { return false }
            return press(.fraction) { fractionAction() }
        case .plus, .minus, .times:
            // The ⁺∕₋ key opens the calculator; the operator typed goes straight in after the
            // number standing, so "100+50⏎" reads as it is typed.
            guard configuration.showsCalculator else { return false }
            let op: CalculatorEngine.Operator = input == .plus ? .add : (input == .minus ? .subtract : .multiply)
            return press(.sign) { enterCalculatorMode(); calcOp(op) }
        case .equals: return false
        case .backspace: return press(.right(0)) { deleteAction() }
        case .clear: return press(.right(1)) { clearAction() }
        case .enter:
            guard hasAction else { return false }
            return press(.action) { onAction() }
        case .tab: return false
        }
    }

    private func press(_ key: PadKey, _ perform: () -> Void) -> Bool {
        keyDown = key
        keyDownAt = Date()
        perform()
        return true
    }

    /// The key comes up, held long enough to be seen (a typed key is down for a few frames).
    private func releaseKey() {
        let held = keyDown
        let wait = max(0, 0.1 - Date().timeIntervalSince(keyDownAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            if keyDown == held { keyDown = nil }
        }
    }

    // MARK: - Calculator actions

    private func enterCalculatorMode() {
        calculator = CalculatorEngine(
            initialValue: Self.parse(displayString),
            maxDigitCount: configuration.maxDigitCount
        )
        withAnimation(.interactiveSpring(duration: 0.35)) { mode = .calculator }
    }

    private func exitCalculatorMode() {
        let result = calculator.currentValue
        displayString = CalculatorEngine.format(result)
        value = result; isSelectAll = true
        withAnimation(.interactiveSpring(duration: 0.35)) { mode = .numpad }
    }

    private func calcDecimal() { calculator.inputDecimal() }
    private func calcDelete()  { calculator.delete() }
    private func calcClear()   { calculator.clear() }
    private func calcOp(_ op: CalculatorEngine.Operator) { calculator.inputOperator(op) }
}

// MARK: - Convenience initializers

public extension GlassNumPad where AuxiliaryContent == EmptyView, Header == EmptyView {
    /// Standard initializer — no auxiliary button, no header (matches pre-aux callers).
    init(
        value: Binding<Double>,
        configuration: Configuration = .init(),
        @ViewBuilder capsuleLabel: () -> CapsuleLabel,
        @ViewBuilder pickerContent: () -> PickerContent,
        @ViewBuilder actionButton: () -> ActionContent,
        onAction: @escaping () -> Void = {}
    ) {
        self.init(
            value: value, configuration: configuration,
            capsuleLabel: capsuleLabel, pickerContent: pickerContent,
            actionButton: actionButton, auxiliaryButton: { EmptyView() },
            header: { EmptyView() },
            onAction: onAction, onAuxiliaryAction: {}
        )
    }
}

public extension GlassNumPad
where CapsuleLabel == EmptyView, PickerContent == EmptyView, AuxiliaryContent == EmptyView, Header == EmptyView {
    init(value: Binding<Double>, configuration: Configuration = .init(),
         @ViewBuilder actionButton: () -> ActionContent, onAction: @escaping () -> Void = {}) {
        self.init(value: value,
                  configuration: .init(accentColor: configuration.accentColor, clearColor: configuration.clearColor,
                                       sheetHeight: configuration.sheetHeight, buttonCornerRadius: configuration.buttonCornerRadius,
                                       buttonSpacing: configuration.buttonSpacing, actionButtonStyle: configuration.actionButtonStyle,
                                       showCapsule: false, showsCalculator: configuration.showsCalculator,
                                       maxDigitCount: configuration.maxDigitCount),
                  capsuleLabel: { EmptyView() }, pickerContent: { EmptyView() },
                  actionButton: actionButton, auxiliaryButton: { EmptyView() },
                  header: { EmptyView() },
                  onAction: onAction, onAuxiliaryAction: {})
    }
}

public extension GlassNumPad where ActionContent == EmptyView, AuxiliaryContent == EmptyView, Header == EmptyView {
    init(value: Binding<Double>, configuration: Configuration = .init(),
         @ViewBuilder capsuleLabel: () -> CapsuleLabel, @ViewBuilder pickerContent: () -> PickerContent) {
        self.init(value: value, configuration: configuration,
                  capsuleLabel: capsuleLabel, pickerContent: pickerContent,
                  actionButton: { EmptyView() }, auxiliaryButton: { EmptyView() },
                  header: { EmptyView() },
                  onAction: {}, onAuxiliaryAction: {})
    }
}

public extension GlassNumPad
where CapsuleLabel == EmptyView, PickerContent == EmptyView, ActionContent == EmptyView, AuxiliaryContent == EmptyView, Header == EmptyView {
    init(value: Binding<Double>, configuration: Configuration = .init()) {
        self.init(value: value,
                  configuration: .init(accentColor: configuration.accentColor, clearColor: configuration.clearColor,
                                       sheetHeight: configuration.sheetHeight, buttonCornerRadius: configuration.buttonCornerRadius,
                                       buttonSpacing: configuration.buttonSpacing, actionButtonStyle: configuration.actionButtonStyle,
                                       showCapsule: false, showsCalculator: configuration.showsCalculator,
                                       maxDigitCount: configuration.maxDigitCount),
                  capsuleLabel: { EmptyView() }, pickerContent: { EmptyView() },
                  actionButton: { EmptyView() }, auxiliaryButton: { EmptyView() },
                  header: { EmptyView() },
                  onAction: {}, onAuxiliaryAction: {})
    }
}
