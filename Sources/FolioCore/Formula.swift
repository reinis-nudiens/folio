import Foundation

public enum FormulaValue: Equatable {
    case empty, number(Double), text(String), boolean(Bool), error(String)

    public var number: Double? {
        switch self {
        case .number(let value): return value
        case .empty: return 0
        case .boolean(let value): return value ? 1 : 0
        case .text(let value): return Double(value)
        case .error: return nil
        }
    }

    public var isNumeric: Bool {
        if case .number = self { return true }
        return false
    }

    public func display(_ style: NumberStyle = .automatic) -> String {
        switch self {
        case .empty: return ""
        case .number(let value): return style.text(value)
        case .text(let value), .error(let value): return value
        case .boolean(let value): return value ? "TRUE" : "FALSE"
        }
    }
}

private enum Token: Equatable {
    case number(Double), word(String), text(String), sheet(String), symbol(String), end
}

private indirect enum Expression {
    case value(FormulaValue)
    case reference(String?, Address)
    case range(String?, CellRange)
    case call(String, [Expression])
    case unary(String, Expression)
    case binary(String, Expression, Expression)
}

private enum FormulaError: Error {
    case invalid
}

private struct Parser {
    let tokens: [Token]
    var position = 0
    var recursion = 0

    init(_ formula: String) throws {
        let characters = Array(formula.dropFirst())
        guard characters.count <= 8_192 else { throw FormulaError.invalid }
        var result: [Token] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace { index += 1; continue }
            if character == "\"" || character == "'" {
                var value = ""
                var closed = false
                index += 1
                while index < characters.count {
                    if characters[index] == character {
                        index += 1
                        if index >= characters.count || characters[index] != character {
                            closed = true
                            break
                        }
                    }
                    value.append(characters[index])
                    index += 1
                }
                guard closed else { throw FormulaError.invalid }
                result.append(character == "\"" ? .text(value) : .sheet(value))
                continue
            }
            if character.isASCII && (character.isNumber || character == ".") {
                let start = index
                while index < characters.count && (characters[index].isNumber || characters[index] == ".") { index += 1 }
                if index < characters.count && "eE".contains(characters[index]) {
                    index += 1
                    if index < characters.count && "+-".contains(characters[index]) { index += 1 }
                    while index < characters.count && characters[index].isNumber { index += 1 }
                }
                guard let value = Double(String(characters[start..<index])), value.isFinite else { throw FormulaError.invalid }
                result.append(.number(value))
                continue
            }
            if character.isLetter || character == "_" || character == "$" {
                let start = index
                while index < characters.count && (characters[index].isLetter || characters[index].isNumber || "_.$".contains(characters[index])) {
                    index += 1
                }
                result.append(.word(String(characters[start..<index])))
                continue
            }
            guard "+-*/^&%=<>(),:!;".contains(character) else { throw FormulaError.invalid }
            index += 1
            var symbol = String(character)
            if index < characters.count && ("<>".contains(character) && characters[index] == "=" || character == "<" && characters[index] == ">") {
                symbol.append(characters[index])
                index += 1
            }
            result.append(.symbol(symbol))
        }
        guard result.count <= 768 else { throw FormulaError.invalid }
        tokens = result + [.end]
    }

    var current: Token { tokens[min(position, tokens.count - 1)] }

    mutating func take() -> Token {
        let token = current
        position += 1
        return token
    }

    mutating func accept(_ symbol: String) -> Bool {
        guard current == .symbol(symbol) else { return false }
        position += 1
        return true
    }

    mutating func parse() throws -> Expression {
        let expression = try expression(minimum: 0)
        guard current == .end else { throw FormulaError.invalid }
        return expression
    }

    mutating func expression(minimum: Int) throws -> Expression {
        recursion += 1
        defer { recursion -= 1 }
        guard recursion <= 64 else { throw FormulaError.invalid }
        var left = try prefix()
        while case .symbol(let operation) = current {
            let precedence: Int
            switch operation {
            case "=", "<>", "<", ">", "<=", ">=": precedence = 1
            case "&": precedence = 2
            case "+", "-": precedence = 3
            case "*", "/": precedence = 4
            case "^": precedence = 5
            case "%":
                position += 1
                left = .unary("%", left)
                continue
            default: return left
            }
            guard precedence >= minimum else { break }
            position += 1
            let right = try expression(minimum: operation == "^" ? precedence : precedence + 1)
            left = .binary(operation, left, right)
        }
        return left
    }

    mutating func prefix() throws -> Expression {
        switch take() {
        case .number(let value): return .value(.number(value))
        case .text(let value): return .value(.text(value))
        case .symbol("("):
            let value = try expression(minimum: 0)
            guard accept(")") else { throw FormulaError.invalid }
            return value
        case .symbol(let sign) where sign == "-" || sign == "+":
            return .unary(sign, try expression(minimum: 5))
        case .word(let word):
            if accept("(") {
                var arguments: [Expression] = []
                if !accept(")") {
                    repeat { arguments.append(try expression(minimum: 0)) } while accept(",") || accept(";")
                    guard accept(")") else { throw FormulaError.invalid }
                }
                return .call(word.uppercased(), arguments)
            }
            if accept("!") { return try reference(sheet: word) }
            if word.uppercased() == "TRUE" { return .value(.boolean(true)) }
            if word.uppercased() == "FALSE" { return .value(.boolean(false)) }
            return try reference(sheet: nil, start: word)
        case .sheet(let name):
            guard accept("!") else { throw FormulaError.invalid }
            return try reference(sheet: name)
        default: throw FormulaError.invalid
        }
    }

    mutating func reference(sheet: String?, start: String? = nil) throws -> Expression {
        let first = start.map(Token.word) ?? take()
        guard case .word(let word) = first, let address = Address(word) else {
            return .value(.error(sheet == nil ? "#NAME?" : "#REF!"))
        }
        if accept(":") {
            guard case .word(let last) = take(), let end = Address(last) else { throw FormulaError.invalid }
            return .range(sheet, CellRange(address, end))
        }
        return .reference(sheet, address)
    }
}

public final class FormulaEngine {
    private struct Key: Hashable {
        let sheet: UUID
        let address: Address
    }

    private let sheets: [UUID: Sheet]
    private let names: [String: UUID]
    private var cache: [Key: FormulaValue] = [:]
    private var visiting: Set<Key> = []

    public init(_ workbook: Workbook) {
        sheets = Dictionary(workbook.sheets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        names = Dictionary(workbook.sheets.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    public func value(_ address: Address, in sheet: UUID) -> FormulaValue {
        let key = Key(sheet: sheet, address: address)
        if let result = cache[key] { return result }
        guard let input = sheets[sheet]?[address].input else { return .empty }
        guard !visiting.contains(key) else { return .error("#CYCLE!") }
        guard visiting.count < 128 else { return .error("#NUM!") }
        let result: FormulaValue
        switch input {
        case .text(let text): result = .text(text)
        case .number(let number): result = .number(number)
        case .boolean(let bool): result = .boolean(bool)
        case .formula(let formula):
            visiting.insert(key)
            defer { visiting.remove(key) }
            do {
                var parser = try Parser(formula)
                result = evaluate(try parser.parse(), in: sheet)
            } catch {
                result = .error("#ERROR!")
            }
        }
        cache[key] = result
        return result
    }

    private func sheetID(_ name: String?, current: UUID) -> UUID? {
        guard let name else { return current }
        return names[name.lowercased()]
    }

    private func evaluate(_ expression: Expression, in sheet: UUID) -> FormulaValue {
        switch expression {
        case .value(let value): return value
        case .reference(let name, let address):
            guard let target = sheetID(name, current: sheet) else { return .error("#REF!") }
            return value(address, in: target)
        case .range: return .error("#VALUE!")
        case .unary(let operation, let expression):
            let result = evaluate(expression, in: sheet)
            if case .error = result { return result }
            guard let number = result.number else { return .error("#VALUE!") }
            switch operation {
            case "-": return .number(-number)
            case "%": return .number(number / 100)
            default: return .number(number)
            }
        case .binary(let operation, let lhs, let rhs):
            return binary(operation, evaluate(lhs, in: sheet), evaluate(rhs, in: sheet))
        case .call(let name, let arguments):
            return call(name, arguments, in: sheet)
        }
    }

    private func binary(_ operation: String, _ left: FormulaValue, _ right: FormulaValue) -> FormulaValue {
        if case .error = left { return left }
        if case .error = right { return right }
        if operation == "&" { return .text(left.display() + right.display()) }
        if ["=", "<>", ">", "<", ">=", "<="].contains(operation) {
            let comparison: ComparisonResult
            if let lhs = left.number, let rhs = right.number {
                comparison = lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
            } else {
                comparison = left.display().caseInsensitiveCompare(right.display())
            }
            switch operation {
            case "=": return .boolean(comparison == .orderedSame)
            case "<>": return .boolean(comparison != .orderedSame)
            case ">": return .boolean(comparison == .orderedDescending)
            case "<": return .boolean(comparison == .orderedAscending)
            case ">=": return .boolean(comparison != .orderedAscending)
            default: return .boolean(comparison != .orderedDescending)
            }
        }
        guard let lhs = left.number, let rhs = right.number else { return .error("#VALUE!") }
        let result: Double
        switch operation {
        case "+": result = lhs + rhs
        case "-": result = lhs - rhs
        case "*": result = lhs * rhs
        case "/":
            guard rhs != 0 else { return .error("#DIV/0!") }
            result = lhs / rhs
        default: result = pow(lhs, rhs)
        }
        return result.isFinite ? .number(result) : .error("#NUM!")
    }

    private func call(_ name: String, _ arguments: [Expression], in sheet: UUID) -> FormulaValue {
        if name == "IF" {
            guard (2...3).contains(arguments.count) else { return .error("#N/A") }
            let condition = evaluate(arguments[0], in: sheet)
            if case .error = condition { return condition }
            guard let number = condition.number else { return .error("#VALUE!") }
            if number != 0 { return evaluate(arguments[1], in: sheet) }
            return arguments.count == 3 ? evaluate(arguments[2], in: sheet) : .boolean(false)
        }
        if name == "IFERROR" {
            guard arguments.count == 2 else { return .error("#N/A") }
            let result = evaluate(arguments[0], in: sheet)
            if case .error("#CYCLE!") = result { return result }
            if case .error = result { return evaluate(arguments[1], in: sheet) }
            return result
        }
        let aggregations = ["SUM", "AVERAGE", "MIN", "MAX", "COUNT", "COUNTA", "AND", "OR"]
        guard aggregations.contains(name) || ["ABS", "ROUND"].contains(name) else { return .error("#NAME?") }
        var values: [FormulaValue] = []
        for argument in arguments {
            if case .range(let target, let range) = argument {
                guard let target = sheetID(target, current: sheet), let source = sheets[target] else { return .error("#REF!") }
                if range.count > 20_000 {
                    for key in source.cells.keys {
                        guard let address = Address(key), range.contains(address) else { continue }
                        values.append(value(address, in: target))
                    }
                } else {
                    for row in range.rows {
                        for column in range.columns {
                            let cell = value(Address(row, column), in: target)
                            if cell != .empty { values.append(cell) }
                        }
                    }
                }
            } else if case .reference = argument {
                let cell = evaluate(argument, in: sheet)
                if cell != .empty { values.append(cell) }
                else if !aggregations.contains(name) { values.append(.number(0)) }
            } else {
                values.append(evaluate(argument, in: sheet))
            }
        }
        if let cycle = values.first(where: { $0 == .error("#CYCLE!") }) { return cycle }
        if name == "COUNTA" { return .number(Double(values.filter { $0 != .empty }.count)) }
        if name != "COUNT", let error = values.first(where: { if case .error = $0 { return true }; return false }) { return error }
        let numbers = values.filter(\.isNumeric).compactMap(\.number)
        switch name {
        case "SUM", "AVERAGE":
            if name == "AVERAGE" && numbers.isEmpty { return .error("#DIV/0!") }
            let sum = numbers.reduce(0, +)
            let result = name == "SUM" ? sum : sum / Double(numbers.count)
            return result.isFinite ? .number(result) : .error("#NUM!")
        case "MIN": return .number(numbers.min() ?? 0)
        case "MAX": return .number(numbers.max() ?? 0)
        case "COUNT": return .number(Double(numbers.count))
        case "AND", "OR":
            let choices = values.compactMap(\.number)
            guard !choices.isEmpty else { return .error("#VALUE!") }
            return .boolean(name == "AND" ? choices.allSatisfy { $0 != 0 } : choices.contains { $0 != 0 })
        case "ABS":
            guard values.count == 1, let first = values[0].number else { return .error("#VALUE!") }
            return .number(abs(first))
        default:
            guard values.count == 2, let value = values[0].number, let digits = values[1].number, abs(digits) <= 100 else {
                return .error("#VALUE!")
            }
            let multiplier = pow(10, digits.rounded(.towardZero))
            let rounded = (value * multiplier).rounded() / multiplier
            return rounded.isFinite ? .number(rounded) : .error("#NUM!")
        }
    }
}

public enum FormulaReferences {
    public static func renamingSheet(_ old: String, to new: String, in formula: String) -> String {
        let characters = Array(formula)
        let replacement = "'" + new.replacingOccurrences(of: "'", with: "''") + "'"
        var index = 0
        var output = ""
        while index < characters.count {
            let first = index
            let character = characters[index]
            if character == "\"" || character == "'" {
                index += 1
                var name = ""
                var closed = false
                while index < characters.count {
                    let current = characters[index]
                    index += 1
                    if current == character {
                        if index < characters.count, characters[index] == character { index += 1 }
                        else { closed = true; break }
                    }
                    name.append(current)
                }
                if character == "'", closed, index < characters.count, characters[index] == "!",
                   name.caseInsensitiveCompare(old) == .orderedSame {
                    output += replacement
                } else { output += String(characters[first..<index]) }
            } else if character.isLetter || character == "_" || character == "$" || character.isNumber {
                while index < characters.count && (characters[index].isLetter || characters[index].isNumber || "_.$".contains(characters[index])) {
                    index += 1
                }
                let name = String(characters[first..<index])
                if index < characters.count, characters[index] == "!", name.caseInsensitiveCompare(old) == .orderedSame {
                    output += replacement
                } else { output += name }
            } else {
                output.append(character)
                index += 1
            }
        }
        return output
    }
}
