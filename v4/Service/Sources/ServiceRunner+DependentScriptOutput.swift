import Commands
import ServiceIPC
import WorkflowRuntime

extension ServiceRunner.Dispatcher.Input {
  struct OutputConsumer {
    let action: ServiceRunner.Action
    let parts: [TemplatePart]
    let pending: Set<String>

    var hasCurrentInputs: Bool { pending.isEmpty }

    func validatePartial(
      _ values: [String: String], typing: Bool = false, failure: ServiceWorkflowValues.Failure,
    ) throws {
      var known = ""
      var prefix: String?
      for part in parts {
        let text: Substring
        switch part {
        case let .literal(literal):
          text = literal
        case let .variable(name):
          if pending.contains(name) {
            if prefix == nil { prefix = known }
            continue
          }
          text = (values[name] ?? "$" + name)[...]
        }
        guard known.utf8.count + text.utf8.count <= 16384 else { throw failure }

        known += text
      }
      guard !known.utf8.contains(0) else { throw failure }

      // A hole can join Unicode graphemes, but cannot merge two printable ASCII characters.
      if typing, (prefix ?? known).count > 256 || known.utf8.lazy.filter({ (0x20 ... 0x7E).contains($0) }).count > 256 {
        throw failure
      }
    }
  }

  var dependentScriptOutput: [OutputConsumer] {
    guard let name = step.metadata.variableName, !name.isEmpty,
          context.snapshot.contextVariables[name] == nil else { return [] }

    var names = Set(context.variables.keys).union(context.snapshot.contextVariables.keys)
    names.insert(name)
    var consumers: [OutputConsumer] = []
    var futureValues: Set<String> = []
    for (action, writtenVariable) in remainingOutputs {
      if let action, let input = action.scriptOutputInput {
        var tokens = names
        if case .text = action {
          tokens.formUnion(Command.ContextVariable.referenced(in: input).filter { $0 != .selectedText }.map(\.rawValue))
        }
        let parts = Self.templateParts(input, names: tokens)
        let referenced = Set(parts.compactMap(\.variableName))
        if referenced.contains(name) {
          consumers.append(.init(action: action, parts: parts, pending: referenced.intersection(futureValues)))
        }
      }
      if writtenVariable == name { break }
      if let variable = writtenVariable {
        names.insert(variable)
        if context.snapshot.contextVariables[variable] == nil { futureValues.insert(variable) }
      }
    }
    return consumers
  }

  private typealias OutputStep = (ServiceRunner.Action?, String?)

  private var remainingOutputs: [OutputStep] {
    (request.continuation ?? []).flatMap { part in
      [(nil, part.overwrittenVariable)] + Self.outputSteps(part.steps)
    }
  }

  func validateScriptOutput(_ output: String?, usedBy consumers: [OutputConsumer]) throws {
    guard !consumers.isEmpty else { return }

    try Task.checkCancellation()
    guard let output, Command.Text.Insertion(input: output).isValid,
          let name = step.metadata.variableName else { throw ServiceIPC.Failure.workflowFailed }

    var values = ServiceWorkflowValues.inputVariables(context.variables, snapshot: context.snapshot.contextVariables)
    values[name] = output
    for consumer in consumers {
      switch consumer.action {
      case let .text(insertion):
        if consumer.hasCurrentInputs {
          _ = try ServiceWorkflowValues.resolve(insertion, variables: values)
        } else {
          try consumer.validatePartial(values, typing: insertion.mode == .typing, failure: .invalidText)
        }
      case let .open(command):
        if consumer.hasCurrentInputs {
          _ = try ServiceWorkflowValues.resolve(command, variables: values)
        } else {
          try consumer.validatePartial(values, failure: .invalidOpenDestination)
        }
      default: break
      }
    }
  }

  private static func outputSteps(
    _ steps: some Sequence<ServiceRunner.Dispatcher.Step>,
  ) -> [OutputStep] {
    steps.filter(\.metadata.isEnabled).flatMap { step in
      let entry: OutputStep = (step.payload, step.metadata.variableName)
      guard case let .runWorkflow(_, children) = step.payload else { return [entry] }

      return outputSteps(children) + [entry]
    }
  }

  enum TemplatePart {
    case literal(Substring)
    case variable(String)

    var variableName: String? {
      guard case let .variable(name) = self else { return nil }

      return name
    }
  }

  private static func templateParts(_ input: String, names: Set<String>) -> [TemplatePart] {
    let tokens = names.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    var remaining = input[...]
    var parts: [TemplatePart] = []
    while let dollar = remaining.firstIndex(of: "$") {
      parts.append(.literal(remaining[..<dollar]))
      let suffix = remaining[remaining.index(after: dollar)...]
      if let name = tokens.first(where: { suffix.hasPrefix($0) }) {
        parts.append(.variable(name))
        remaining = suffix.dropFirst(name.count)
      } else {
        parts.append(.literal(remaining[dollar ... dollar]))
        remaining = suffix
      }
    }
    parts.append(.literal(remaining))
    return parts
  }
}

private extension ServiceRunner.Action {
  var scriptOutputInput: String? {
    switch self {
    case let .text(insertion): insertion.input
    case let .open(command): command.path
    default: nil
    }
  }
}
