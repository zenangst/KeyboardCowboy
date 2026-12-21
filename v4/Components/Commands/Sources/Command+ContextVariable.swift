public extension Command {
  enum ContextVariable: String, CaseIterable, Sendable {
    case selectedText = "SELECTED_TEXT"
    case filePath = "FILEPATH"
    case file = "FILE"
    case filename = "FILENAME"
    case fileExtension = "EXTENSION"
    case directory = "DIRECTORY"
    case currentWorkingDirectory = "CURRENT_WORKING_DIRECTORY"
    case pasteboard = "PASTEBOARD"

    public var usesDocument: Bool { self != .selectedText && self != .pasteboard }
    public var usesAccessibility: Bool { self != .pasteboard }

    private static let longestFirst = allCases.sorted { $0.rawValue.count > $1.rawValue.count }

    private struct HereDocument {
      let delimiter: String
      let expands: Bool
      let stripTabs: Bool

      init?(_ input: inout Substring) {
        stripTabs = input.first == "-"
        if stripTabs { input.removeFirst() }
        while true {
          input = input.drop(while: { $0 == " " || $0 == "\t" })
          guard input.hasPrefix("\\\n") else { break }

          input = input.dropFirst(2)
        }
        let start = input.startIndex
        var word = ""
        var quote: Character?
        var quoted = false
        while let next = input.first {
          if quote == nil, " \t\n;|&()<>".contains(next) { break }
          input.removeFirst()
          if next == quote {
            quote = nil
          } else if quote == nil, next == "'" || next == "\"" {
            quote = next
            quoted = true
          } else if next == "\\", quote != "'", let escaped = input.first, Self.canEscape(escaped, in: quote) {
            input.removeFirst()
            if escaped == "\n" { continue }
            quoted = true
            word.append(escaped)
          } else {
            word.append(next)
          }
        }
        guard input.startIndex != start, quote == nil else { return nil }

        delimiter = word
        expands = !quoted
      }

      private static func canEscape(_ character: Character, in quote: Character?) -> Bool {
        quote == nil || "\\\"$`\n".contains(character)
      }

      func bodyLine(in input: Substring) -> (content: Substring, rest: Substring) {
        var line = input.prefix(while: { $0 != "\n" })
        var rest = input[line.endIndex...]
        var joined = ""
        // Only an unescaped trailing backslash joins lines before delimiter comparison.
        while expands, !rest.isEmpty, line.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 {
          joined.append(contentsOf: line.dropLast())
          rest.removeFirst()
          line = rest.prefix(while: { $0 != "\n" })
          rest = rest[line.endIndex...]
        }
        if !joined.isEmpty {
          joined.append(contentsOf: line)
          line = joined[...]
        }
        return (stripTabs ? line.drop(while: { $0 == "\t" }) : line, rest.dropFirst())
      }
    }

    /// Unlike legacy text templates, bare shell references consume the entire identifier.
    public static func referenced(inShell source: String) -> Set<Self> {
      var scanner = ShellScanner(remaining: source[...])
      return scanner.scan()
    }

    private struct Scope {
      var doubleQuoted = false
      var arithmetic = false
      var documents: [HereDocument] = []
      var inBody = false

      /// Bodies start after the command line, in redirection order.
      mutating func advanceDocuments(in remaining: inout Substring) {
        inBody = false
        while let document = documents.first, !remaining.isEmpty {
          let (content, rest) = document.bodyLine(in: remaining)
          if content.utf8.elementsEqual(document.delimiter.utf8) {
            documents.removeFirst()
          } else if document.expands {
            inBody = true
            break
          }
          remaining = rest
        }
      }
    }

    private struct ShellScanner {
      var remaining: Substring
      var references: Set<ContextVariable> = []
      var scope = Scope()
      var enclosing: [Scope] = []
      var wordStart = true

      mutating func scan() -> Set<ContextVariable> {
        while let character = remaining.popFirst() {
          if character == "\n", !scope.doubleQuoted, !scope.documents.isEmpty {
            scope.advanceDocuments(in: &remaining)
            wordStart = true
            continue
          }
          // Quotes and comments are ordinary text in an expanding body.
          if scope.inBody, character != "$", character != "\\", character != "`" { continue }
          switch character {
          case "`": readBackticks()
          case "$": readExpansion()
          case "\\": if remaining.popFirst() != "\n" { wordStart = false }
          default: readSyntax(character)
          }
        }
        return references
      }

      mutating func skipContinuations() {
        while remaining.hasPrefix("\\\n") { remaining = remaining.dropFirst(2) }
      }

      /// Backticks remove one layer of escapes before the inner shell parses quotes.
      mutating func readBackticks() {
        wordStart = false
        var command = ""
        while let next = remaining.popFirst() {
          if next == "`" {
            references.formUnion(ContextVariable.referenced(inShell: command))
            break
          }
          if next == "\\", let escaped = remaining.first, "\\$`\n".contains(escaped) {
            remaining.removeFirst()
            if escaped != "\n" { command.append(escaped) }
          } else {
            command.append(next)
          }
        }
      }

      mutating func readSyntax(_ character: Character) {
        switch character {
        case "<" where !scope.doubleQuoted && !scope.arithmetic:
          skipContinuations()
          guard remaining.first == "<" else {
            wordStart = true
            return
          }

          remaining.removeFirst()
          skipContinuations()
          if remaining.first == "<" {
            remaining.removeFirst() // Here-string, not a document.
          } else if let document = HereDocument(&remaining) {
            scope.documents.append(document)
          }
        case "'" where !scope.doubleQuoted:
          // Backslashes have no special meaning inside ordinary single quotes.
          remaining = remaining.drop(while: { $0 != "'" }).dropFirst()
        case "\"":
          scope.doubleQuoted.toggle()
        case "#" where !scope.doubleQuoted && wordStart:
          remaining = remaining.drop(while: { $0 != "\n" })
        case "(" where !scope.doubleQuoted && (!enclosing.isEmpty || remaining.first == "("):
          enclosing.append(scope)
          scope.arithmetic = scope.arithmetic || remaining.first == "("
          scope.documents = []
          wordStart = true
          return
        case ")" where !scope.doubleQuoted && !enclosing.isEmpty:
          scope = enclosing.removeLast()
        default:
          wordStart = !scope.doubleQuoted && " \t\n;|&()<>".contains(character)
          return
        }
        wordStart = false
      }

      mutating func readExpansion() {
        skipContinuations()
        wordStart = false
        if remaining.first == "(" {
          // A command substitution starts its own quoting context.
          remaining.removeFirst()
          enclosing.append(scope)
          scope = Scope(arithmetic: remaining.first == "(")
          wordStart = true
        } else if !scope.inBody, !scope.doubleQuoted, remaining.first == "'" {
          remaining.removeFirst()
          while let literal = remaining.popFirst(), literal != "'" {
            if literal == "\\" { _ = remaining.popFirst() }
          }
        } else if remaining.first == "$" {
          remaining.removeFirst()
        } else if let first = remaining.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*/)?.output {
          var name = String(first)
          remaining = remaining[first.endIndex...]
          // Join continued identifier fragments before checking for a private variable.
          while remaining.hasPrefix("\\\n") {
            remaining = remaining.dropFirst(2)
            if let suffix = remaining.prefixMatch(of: /[A-Za-z0-9_]+/)?.output {
              name.append(contentsOf: suffix)
              remaining = remaining[suffix.endIndex...]
            }
          }
          if let variable = ContextVariable(rawValue: name) { references.insert(variable) }
        }
      }
    }

    public static func referenced(in input: String) -> Set<Self> {
      var references: Set<Self> = []
      var remaining = input[...]
      while let dollar = remaining.firstIndex(of: "$") {
        remaining = remaining[remaining.index(after: dollar)...]
        if let variable = longestFirst.first(where: { remaining.hasPrefix($0.rawValue) }) {
          references.insert(variable)
          remaining = remaining.dropFirst(variable.rawValue.count)
        }
      }
      return references
    }
  }
}
