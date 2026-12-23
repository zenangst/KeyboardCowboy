import Commands
import Foundation

/// One input stream per configuration. Matching does not approve deletion or command execution.
public final class NativeSnippetMatcher {
  public struct Destination: Equatable, Sendable {
    public let bundle: String
    /// Renew on any focus, process, window, field or selection change, even when returning to the same field.
    public let focus: UUID

    public init(bundle: String, focus: UUID) {
      self.bundle = bundle
      self.focus = focus
    }
  }

  public struct Match {
    public let address: ConfigurationWriter.WorkflowAddress
    public var workflowID: String { address.workflowID }
    public let insertions: [Command.Text.Insertion]?
    fileprivate let token = UUID()
  }

  private struct Entry {
    let bundles: [String]?
    let text: String
    let address: ConfigurationWriter.WorkflowAddress
    let insertions: [Command.Text.Insertion]?
  }

  private let entries: [Entry]
  private var destination: Destination?
  private var prefix = ""
  private var caretOffset: Int?
  private var pending: Match?
  private var blocked = false

  public init?(_ configuration: ConfigurationDocument.Configuration) {
    guard !configuration.id.isEmpty, configuration.legacyFields == nil,
          Set(configuration.groups.map(\.id)).count == configuration.groups.count else { return nil }

    var entries = [Entry]()
    for group in configuration.groups where group.isEnabled {
      for row in group.workflows where row.isEnabled && !row.commands.isEmpty {
        guard let snippet = row.snippetBinding, !snippet.text.isEmpty else { continue }

        // An unsupported local claim must not expose a different global workflow.
        guard !group.id.isEmpty, !row.id.isEmpty, !snippet.id.isEmpty,
              group.workflows.count(where: { $0.id == row.id }) == 1,
              row.commands.contains(where: \.isEffectivelyEnabled),
              !group.hasUserModes, group.legacyFields == nil, group.rule == nil,
              let rule = group.applicationRule, rule.isValid else { return nil }

        let bundles: [String]?
        switch rule {
        case .all: bundles = nil
        case let .allow(ids): bundles = ids
        case .disallow: return nil
        }
        let address = ConfigurationWriter.WorkflowAddress(
          configurationID: configuration.id, groupID: group.id, workflowID: row.id,
        )
        entries.append(.init(bundles: bundles, text: snippet.text, address: address, insertions: row.snippetInsertions))
      }
    }
    self.entries = entries
  }

  public func cancel() {
    prefix = ""
    caretOffset = nil
    destination = nil
    pending = nil
    blocked = false
  }

  public func blockUntilBoundary(at target: Destination) {
    cancel()
    destination = target
    blocked = true
  }

  /// Feed committed characters only. Cancel for navigation, editing, composition or uncertain input.
  public func receive(_ character: Character, at target: Destination, caret: Int) -> Match? {
    if destination != target || pending != nil { cancel() }
    let width = character.utf16.count
    guard !target.bundle.isEmpty, !character.isWhitespace,
          !character.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
      cancel()
      return nil
    }
    guard !blocked else { return nil }
    guard caret >= width, caret != NSNotFound, caretOffset == nil || caretOffset == caret - width else {
      cancel()
      return nil
    }

    destination = target
    caretOffset = caret
    prefix.append(character)
    let candidates = entries.filter {
      ($0.bundles?.contains(target.bundle) ?? true) && $0.text.utf8.starts(with: prefix.utf8)
    }
    guard !candidates.isEmpty else {
      // A mismatch is not a new word boundary.
      blockUntilBoundary(at: target)
      return nil
    }

    let exact = candidates.filter { $0.text.utf8.count == prefix.utf8.count }
    let scoped = exact.filter { $0.bundles != nil }
    let winners = scoped.isEmpty ? exact : scoped
    guard winners.count == 1 else { return nil }

    pending = Match(address: winners[0].address, insertions: winners[0].insertions)
    return pending
  }

  /// The caller must compare and replace atomically, never post a series of backspaces.
  public func consume(_ match: Match, at target: Destination, text: String, selection: NSRange) -> NSRange? {
    guard pending?.token == match.token else { return nil }

    defer { cancel() }
    guard destination == target, selection.length == 0, selection.location == caretOffset,
          selection.location <= text.utf16.count,
          let caret = Range(selection, in: text)?.lowerBound else { return nil }

    let suffix = text[..<caret].suffix(prefix.count)
    guard suffix.utf8.elementsEqual(prefix.utf8) else { return nil }

    return NSRange(suffix.startIndex ..< caret, in: text)
  }
}

private extension ConfigurationDocument.Workflow {
  /// Keep unsupported matches as owners. Never delete a snippet for a partially executable workflow.
  var snippetInsertions: [Command.Text.Insertion]? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard !hasExplicitActivation, legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          trigger == nil, keyboardBinding == nil, applicationBindings == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.allSatisfy({ $0.legacyPayload == nil && $0.migrationReview == nil && !$0.id.isEmpty }),
          Set(commands.map(\.id)).count == commands.count,
          case let .steps(steps) = executionSupport, steps.count == enabled.count else { return nil }

    var insertions = [Command.Text.Insertion]()
    for step in steps {
      guard case let .text(text) = step, text.mode == .instant, text.actions.isEmpty,
            text.meta.notification == nil, text.meta.variableName == nil,
            text.meta.delay.map({ (0 ... 60000).contains($0) }) ?? true,
            !text.input.contains("$"),
            !text.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains)
      else { return nil }

      insertions.append(text)
    }
    return insertions
  }
}
