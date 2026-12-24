import Commands
import Configuration
import Foundation
import WorkflowRuntime

/// Isolated rehearsal only. No interpreter, event posting, approval store or destination writes.
@MainActor
struct ScriptDependencyPreview {
  struct Recipient: Equatable {
    let destination: NativeSnippetMatcher.Destination
    let processID: Int32
    let revision: UUID
    let selection: NSRange
  }

  enum Review: Equatable {
    case capture(String)
    case producer(String, Data)
    case intervening(String)
    case text(String, Data)
    case jxa(String, Data)
  }

  let workflow: ConfigurationDocument.Workflow
  let recipient: Recipient
  /// Return nil for secure input, marked text, multiple selections or unavailable focus.
  let current: () -> Recipient?
  let authorize: (ConfigurationDocument.Workflow, Recipient, Review) -> Bool

  private var isCurrent: Bool {
    !Task.isCancelled && recipient.processID > 0 && !recipient.destination.bundle.isEmpty && current() == recipient
  }

  private func permits(_ review: Review) -> Bool {
    isCurrent && authorize(workflow, recipient, review) && isCurrent
  }

  private enum Action: Sendable {
    case producer(String)
    case intervening
    case text(Command.Text.Insertion)
    case jxa(String)
  }

  private enum Failure: Error { case refused }

  func resolve(
    read: () -> SnippetSession.Field?,
    simulate: @escaping @MainActor (Review) async throws -> String?,
  ) async throws -> Data? {
    try Task.checkCancellation()
    guard let steps = steps(read: read), let name = steps.first?.metadata.variableName else { return nil }

    let request = WorkflowRuntime.Request(workflowID: workflow.id, origin: .manual, steps: steps)
    let executor = WorkflowRuntime.Executor<Action, Data?>(
      failurePolicy: { _, _, _ in .abort },
      dispatch: { step, _, context in
        let id = step.metadata.id
        let review: Review
        var result: Data?
        switch step.payload {
        case let .producer(source): review = .producer(id, Data(source.utf8))
        case .intervening: review = .intervening(id)
        case let .text(insertion):
          guard context.variables[name] != nil else { throw Failure.refused }

          let text = try ServiceWorkflowValues.resolve(insertion, variables: context.variables)
          let bytes = Data(text.input.utf8)
          review = .text(id, bytes)
          result = bytes
        case let .jxa(template):
          guard let output = context.variables[name] else { throw Failure.refused }

          let source = template.replacingOccurrences(of: "$" + name, with: output, options: .literal)
          let bytes = Data(source.utf8)
          review = .jxa(id, bytes)
          result = bytes
        }
        guard permits(review), let output = try await simulate(review), permits(review), !output.utf8.contains(0)
        else { throw Failure.refused }

        return .init(snapshot: result, output: output)
      },
    )
    do {
      let result = try await executor.run(request, from: .init(snapshot: nil))
      return isCurrent ? result.context.snapshot : nil
    } catch Failure.refused {
      return nil
    }
  }

  private func steps(read: () -> SnippetSession.Field?) -> [WorkflowRuntime.Step<Action>]? {
    let rows = workflow.commands.filter(\.isEffectivelyEnabled)
    guard workflow.isEnabled, workflow.execution == "serial", !workflow.id.isEmpty,
          workflow.commands.allSatisfy({ !$0.id.isEmpty && !$0.hasConflictingIdentity && $0.legacyPayload == nil }),
          Set(workflow.commands.map(\.id)).count == workflow.commands.count,
          let first = rows.first, let last = rows.last, first.kind == "scriptCommand" else { return nil }

    switch first.content {
    case let .selectionProducer(script, consumerID):
      guard rows.count == 3,
            let middle = rows[1].editableMenuBarCommand?.meta ?? rows[1].editableKeyboardSequence?.meta,
            consumerID == last.id, let insertion = last.editableTextInsertion,
            insertion.mode == .instant, insertion.actions.isEmpty,
            let name = script.meta.variableName, valid(name), middle.variableName != name,
            insertion.input == "$" + name, let source = capture(script, read: read)
      else { return nil }

      return [
        .init(metadata: script.meta, payload: .producer(source)),
        .init(metadata: middle, payload: .intervening),
        .init(metadata: insertion.meta, payload: .text(insertion)),
      ]

    case .script:
      guard rows.count == 2, case let .outputJXA(script, producerID, name) = last.content,
            first.id == producerID, valid(name), let shell = first.editableLiteralInlineShell,
            shell.command.meta.variableName == name, shell.command.shellExecution == .shell,
            script.kind == .appleScript(variant: .jxa), script.shellExecution == nil,
            case let .inline(template) = script.source, !template.utf8.contains(0),
            let reference = template.firstMatch(of: /\$([A-Za-z_][A-Za-z0-9_]*)/), reference.1 == name,
            template.utf8.count(where: { $0 == 36 }) == 1 else { return nil }

      return [
        .init(metadata: shell.command.meta, payload: .producer(shell.source)),
        .init(metadata: script.meta, payload: .jxa(template)),
      ]

    default: return nil
    }
  }

  private func valid(_ name: String) -> Bool {
    name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil && Command.ContextVariable.referenced(in: "$" + name).isEmpty
  }

  private func capture(_ script: Command.Script, read: () -> SnippetSession.Field?) -> String? {
    guard script.kind == .shellScript, script.shellExecution == nil, case let .inline(template) = script.source,
          template.contains("$SELECTED_TEXT"), template.firstMatch(of: /\$SELECTED_TEXT[A-Za-z0-9_]/) == nil,
          !template.replacingOccurrences(of: "$SELECTED_TEXT", with: "").contains("$"),
          recipient.selection.length > 0, permits(.capture(script.id)), let field = read(), isCurrent,
          field.destination == recipient.destination, field.processID == recipient.processID,
          field.revision == recipient.revision, field.selection == recipient.selection,
          let range = Range(field.selection, in: field.text) else { return nil }

    let source = template.replacingOccurrences(of: "$SELECTED_TEXT", with: String(field.text[range]), options: .literal)
    return source.utf8.contains(0) ? nil : source
  }
}
