import Foundation

/// A simple four-function calculator that builds up a multi-term expression
/// and only evaluates when `=` is pressed (left-to-right, no precedence).
struct CalculatorEngine {

    /// Default cap on digit characters per operand when no explicit limit is supplied.
    static let defaultMaxDigitCount = 12

    enum Operator: String {
        case add = "+"
        case subtract = "−"
        case multiply = "×"
        case divide = "÷"
    }

    /// The raw operand being typed.
    private(set) var display: String = "0"

    /// The full expression string shown to the user (e.g. "50+3+7").
    private(set) var expression: String = "0"

    /// Committed terms in the expression.
    private var terms: [Double] = []
    /// Operators between terms. Count is always `terms.count` or `terms.count - 1`.
    private var ops: [Operator] = []
    private var isTyping = false

    /// Maximum digit characters allowed in a single operand.
    var maxDigitCount: Int = CalculatorEngine.defaultMaxDigitCount

    /// Initialize with a starting value (carried over from the numpad).
    init(initialValue: Double = 0, maxDigitCount: Int = CalculatorEngine.defaultMaxDigitCount) {
        let formatted = Self.format(initialValue)
        display = formatted
        expression = formatted
        terms = [initialValue]
        self.maxDigitCount = maxDigitCount
    }

    // MARK: - Input

    mutating func inputDigit(_ digit: Int) {
        if isTyping {
            if display == "0" && digit == 0 { return }
            if display == "0" {
                display = "\(digit)"
            } else {
                guard Self.digitCount(in: display) < maxDigitCount else { return }
                display += "\(digit)"
            }
        } else {
            display = "\(digit)"
            isTyping = true
        }
        rebuildExpression()
    }

    mutating func inputDecimal() {
        if !isTyping {
            display = "0."
            isTyping = true
        } else if !display.contains(".") {
            display += "."
        }
        rebuildExpression()
    }

    static func digitCount(in s: String) -> Int {
        s.reduce(0) { $1.isNumber ? $0 + 1 : $0 }
    }

    mutating func inputOperator(_ op: Operator) {
        if isTyping {
            commitCurrentInput()
            ops.append(op)
        } else if ops.count == terms.count {
            // User changed operator without typing a number — replace last op
            ops[ops.count - 1] = op
        } else {
            // After evaluate or init — just add the operator
            ops.append(op)
        }
        isTyping = false
        rebuildExpression()
    }

    /// Evaluate the full expression and return the result.
    @discardableResult
    mutating func evaluate() -> Double {
        if isTyping {
            commitCurrentInput()
        }

        let result = Self.evaluateAll(terms: terms, ops: ops)

        terms = [result]
        ops = []
        isTyping = false
        display = Self.format(result)
        expression = Self.format(result)
        return result
    }

    mutating func clear() {
        terms = [0]
        ops = []
        display = "0"
        expression = "0"
        isTyping = false
    }

    /// ⌫: removes the last character of the expression as it reads, through an operator and
    /// back into the number before it ("100+100" → "100+10" → … → "100+" → "100" → "10" → "1"
    /// → "0"). NutriKit #4390: it used to trim only the number being typed and stop at "0", so
    /// "100+100" stuck at "100+0", on the on-screen ⌫ and the keyboard's Backspace alike.
    mutating func delete() {
        if !isTyping {
            if !ops.isEmpty, ops.count == terms.count {
                // A trailing operator ("100+"): take it off and go back to editing the term
                // before it, as if it were being typed.
                ops.removeLast()
                display = Self.format(terms[terms.count - 1])
                isTyping = true
                rebuildExpression()
                return
            }
            // The seeded value, or a result: edit it as if typed (the first ⌫ then trims it).
            display = Self.format(terms.last ?? 0)
            isTyping = true
        }

        var trimmed = display
        if trimmed.count > 1 { trimmed.removeLast() } else { trimmed = "" }
        if trimmed == "-" { trimmed = "" }
        if !trimmed.isEmpty {
            display = trimmed
            rebuildExpression()
            return
        }

        // The number being edited is gone.
        if ops.count >= terms.count {
            // It was the term after an operator: back to "100+".
            display = "0"
            isTyping = false
        } else if terms.count > 1 {
            // It was a committed term after an operator (reached by deleting the operator
            // after it): drop it, back to "100+".
            terms.removeLast()
            display = "0"
            isTyping = false
        } else {
            // The first number: it reads 0, as the numpad's ⌫ leaves it.
            display = "0"
            isTyping = true
        }
        rebuildExpression()
    }

    /// The value that would result if `=` were pressed right now.
    var currentValue: Double {
        var allTerms = terms
        if isTyping {
            let value = Double(display) ?? 0
            if ops.count >= allTerms.count {
                allTerms.append(value)
            } else {
                allTerms[allTerms.count - 1] = value
            }
        }
        return Self.evaluateAll(terms: allTerms, ops: ops)
    }

    // MARK: - Private

    /// Commit the current display as a term.
    private mutating func commitCurrentInput() {
        let value = Double(display) ?? 0
        if ops.count < terms.count {
            // User typed over the current (last) term — replace it
            terms[terms.count - 1] = value
        } else {
            // Pending operator waiting for a new term — append
            terms.append(value)
        }
        isTyping = false
    }

    /// Evaluate terms left-to-right with the given operators.
    private static func evaluateAll(terms: [Double], ops: [Operator]) -> Double {
        guard let first = terms.first else { return 0 }
        var result = first
        for i in 0..<ops.count {
            guard i + 1 < terms.count else { break }
            switch ops[i] {
            case .add:      result += terms[i + 1]
            case .subtract: result -= terms[i + 1]
            case .multiply: result *= terms[i + 1]
            case .divide:   result = terms[i + 1] != 0 ? result / terms[i + 1] : 0
            }
        }
        return result
    }

    /// Rebuilds the expression string from current state.
    private mutating func rebuildExpression() {
        var expr = ""
        for i in 0..<terms.count {
            expr += Self.format(terms[i])
            if i < ops.count {
                expr += ops[i].rawValue
            }
        }
        if isTyping {
            if ops.count >= terms.count {
                // Typing a new term after an operator
                expr += display
            } else {
                // Typing over the last term — replace the formatted term with display
                let lastTermStr = Self.format(terms[terms.count - 1])
                if expr.hasSuffix(lastTermStr) {
                    expr = String(expr.dropLast(lastTermStr.count)) + display
                }
            }
        }
        expression = expr.isEmpty ? "0" : expr
    }

    static func format(_ value: Double) -> String {
        if value == .infinity || value.isNaN { return "0" }
        if value == floor(value) && abs(value) < 1e15 {
            return String(format: "%.0f", value)
        }
        let s = String(format: "%.10f", value)
        var trimmed = s
        while trimmed.hasSuffix("0") { trimmed.removeLast() }
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        return trimmed
    }
}
