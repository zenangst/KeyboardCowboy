import Commands
import Foundation

enum ServiceWorkflowValues {
  enum Failure: Error { case invalidText }

  static func shortcutOutput(name: String, stdout: String?) -> String {
    // v3 assigns the display name plus the newline-trimmed stdout, not raw stdout.
    stdout.map { name + " " + $0.trimmingCharacters(in: .newlines) } ?? name
  }

  static func resolve(
    _ insertion: Command.Text.Insertion,
    variables: [String: String],
  ) throws -> Command.Text.Insertion {
    guard !variables.isEmpty, insertion.input.contains("$") else { return insertion }

    let tokens = variables.keys.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    var remaining = insertion.input[...]
    var resolved = ""
    var byteCount = 0
    func append(_ part: Substring) throws {
      byteCount += part.utf8.count
      guard byteCount <= 16384 else { throw Failure.invalidText }

      resolved += part
    }
    while let dollar = remaining.firstIndex(of: "$") {
      try append(remaining[..<dollar])
      remaining = remaining[remaining.index(after: dollar)...]
      // Match the longest known name and never expand dollars inside a replacement.
      if let name = tokens.first(where: { remaining.hasPrefix($0) }), let value = variables[name] {
        try append(value[...])
        remaining = remaining.dropFirst(name.count)
      } else {
        try append("$")
      }
    }
    try append(remaining)

    let result = Command.Text.Insertion(
      input: resolved,
      mode: insertion.mode,
      actions: insertion.actions,
      meta: insertion.meta,
    )
    guard result.isValid else { throw Failure.invalidText }

    return result
  }
}
