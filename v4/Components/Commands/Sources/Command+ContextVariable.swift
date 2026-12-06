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
