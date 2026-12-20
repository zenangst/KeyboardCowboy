import Foundation

extension AccessibilitySystem.Session {
  struct SpotlightCopy {
    typealias Version = (board: UUID, changeCount: Int)
    typealias Receipt = (request: UUID, writer: SearchTransition.Process, version: Version)

    let id = UUID()
    let source: SearchTransition.Process
    let expected: Version
    let selection: String

    /// A change count and matching bytes alone cannot identify the writer.
    func matches(
      currentProcess: () -> SearchTransition.Process?,
      isCurrent: () -> Bool,
      version: () -> Version?,
      receipt: () -> Receipt?,
      utf8Items: () -> [Data]?
    ) -> Bool {
      func owned() -> Bool {
        guard isCurrent(), let process = currentProcess(), process == source,
              let evidence = receipt(), evidence.request == id, evidence.writer == source, evidence.version == expected,
              let current = version(), current == expected else { return false }

        return isCurrent()
      }
      guard owned(), let items = utf8Items(), items.count == 1,
            items[0].elementsEqual(selection.utf8) else { return false }

      return owned()
    }
  }
}
