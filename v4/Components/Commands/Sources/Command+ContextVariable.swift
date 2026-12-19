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
          } else if next == "\\", quote != "'", let escaped = input.first,
                    quote == nil || "\\\"$`\n".contains(escaped)
          {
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
      var references: Set<Self> = []
      var remaining = source[...]
      func skipContinuations() {
        while remaining.hasPrefix("\\\n") { remaining = remaining.dropFirst(2) }
      }
      var doubleQuoted = false
      var arithmetic = false
      typealias Scope = (doubleQuoted: Bool, arithmetic: Bool, documents: [HereDocument], inBody: Bool)
      var enclosing: [Scope] = []
      var documents: [HereDocument] = []
      var inBody = false
      var wordStart = true
      while let character = remaining.popFirst() {
        if character == "\n", !doubleQuoted, !documents.isEmpty {
          // Bodies start after the command line, in redirection order.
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
          wordStart = true
          continue
        }
        // Quotes and comments are ordinary text in an expanding body.
        if inBody, character != "$", character != "\\", character != "`" { continue }
        switch character {
        case "`":
          // Backticks remove one layer of escapes before the inner shell parses quotes.
          var command = ""
          while let next = remaining.popFirst() {
            if next == "`" {
              references.formUnion(referenced(inShell: command))
              break
            }
            if next == "\\", let escaped = remaining.first, "\\$`\n".contains(escaped) {
              remaining.removeFirst()
              if escaped != "\n" { command.append(escaped) }
            } else {
              command.append(next)
            }
          }
        case "<" where !doubleQuoted && !arithmetic:
          skipContinuations()
          guard remaining.first == "<" else {
            wordStart = true
            continue
          }

          remaining.removeFirst()
          skipContinuations()
          if remaining.first == "<" {
            remaining.removeFirst() // Here-string, not a document.
          } else if let document = HereDocument(&remaining) {
            documents.append(document)
          }
        case "'" where !doubleQuoted:
          // Backslashes have no special meaning inside ordinary single quotes.
          guard let end = remaining.firstIndex(of: "'") else { return references }

          remaining = remaining[remaining.index(after: end)...]
        case "\"":
          doubleQuoted.toggle()
        case "\\":
          if remaining.popFirst() == "\n" { continue }
        case "#" where !doubleQuoted && wordStart:
          remaining = remaining.drop(while: { $0 != "\n" })
        case "(" where !doubleQuoted && (!enclosing.isEmpty || remaining.first == "("):
          enclosing.append((doubleQuoted, arithmetic, documents, inBody))
          arithmetic = arithmetic || remaining.first == "("
          documents = []
          wordStart = true
          continue
        case ")" where !doubleQuoted && !enclosing.isEmpty:
          (doubleQuoted, arithmetic, documents, inBody) = enclosing.removeLast()
        case "$":
          skipContinuations()
          if remaining.first == "(" {
            // A command substitution starts its own quoting context.
            remaining.removeFirst()
            enclosing.append((doubleQuoted, arithmetic, documents, inBody))
            arithmetic = remaining.first == "("
            documents = []
            inBody = false
            doubleQuoted = false
            wordStart = true
            continue
          } else if !inBody, !doubleQuoted, remaining.first == "'" {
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
            if let variable = Self(rawValue: name) { references.insert(variable) }
          }
        default:
          wordStart = !doubleQuoted && " \t\n;|&()<>".contains(character)
          continue
        }
        wordStart = false
      }
      return references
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
