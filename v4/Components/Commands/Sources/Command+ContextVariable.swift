public extension Command {
  enum ContextVariable: String, CaseIterable, Sendable {
    case selectedText = "SELECTED_TEXT"
    case filePath = "FILEPATH"

    public static func referenced(in input: String) -> Set<Self> {
      Set(allCases.filter { input.contains("$" + $0.rawValue) })
    }
  }
}
