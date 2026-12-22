import Commands
import Foundation

public extension ConfigurationFile {
  static let serviceBundleIdentifier = "com.zenangst.keyboardcowboy.v4"

  struct ActivationReview: Sendable {
    public struct Workflow: Sendable {
      public let source: ConfigurationDocument.Workflow
      public var id: String { source.id }
      public var name: String { source.name }
      public let groupName: String
      public let configurationName: String
      public var importedKeyboardRoute: ImportedKeyboardRoute? { source.importedKeyboardRoute }
      public var reviewedLayoutConversion: LayoutConversion? { source.reviewedLayoutConversion }

      public init(source: ConfigurationDocument.Workflow, groupName: String, configurationName: String) {
        self.source = source
        self.groupName = groupName
        self.configurationName = configurationName
      }
    }

    public let runnableWorkflows: [Workflow]
    public let keyboardOnlyWorkflows: [Workflow]
    public let workflowsRequiringInlineShellApproval: [Workflow]
    public let legacyTriggerWorkflows: [Workflow]
    public let applicationActivation: ApplicationActivation?
    public let keyboardActivations: [KeyboardActivation]
    public let keyboardSequenceActivations: [KeyboardSequenceActivation]
  }

  struct ApplicationActivation: Sendable {
    public let workflowID: String
    public let bundleIdentifier: String
    public let contexts: Set<String>
    public let companion: Command.Application?
  }

  struct KeyboardActivation: Sendable {
    public let workflowID: String
    public let workflowName: String
    public let chord: ConfigurationDocument.Workflow.KeyboardActivation
    public let peek: Command.Application?
    public internal(set) var originalKey: String?
    /// Apps that claim a global chord, including those with conflicting claims.
    public internal(set) var excludedBundleIdentifiers: Set<String> = []

    struct Signature: Hashable {
      let keyCode: UInt16
      let modifiers: Set<ConfigurationDocument.Workflow.KeyboardActivation.Modifier>
    }

    struct Layer: Hashable {
      let signature: Signature
      let modeID: String?
    }

    var signature: Signature {
      .init(keyCode: chord.keyCode, modifiers: Set(chord.modifiers))
    }

    var layer: Layer { .init(signature: signature, modeID: chord.modeID) }
  }

  struct KeyboardSequenceActivation: Sendable {
    public let workflowID: String
    public let sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation
    public internal(set) var excludedBundleIdentifiers: Set<String> = []

    struct ChordSignature: Hashable {
      let keyCode: UInt16
      let modifiers: Set<ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord.Modifier>
    }

    var signature: [ChordSignature] {
      sequence.chords.map { .init(keyCode: $0.keyCode, modifiers: Set($0.modifiers)) }
    }
  }

  enum RunBlocker: Error {
    case pendingReview, notFound, ambiguousID, disabled, unsupported, requiresExternalContext
  }

  func workflowForRun(_ id: String) throws(RunBlocker) -> ConfigurationDocument.Workflow {
    guard !requiresActivationReview else { throw .pendingReview }

    let matches = configurations.flatMap(\.groups).flatMap { group in
      group.workflows.filter { $0.id == id }.map { (group.isEnabled, $0) }
    }
    guard let (groupEnabled, workflow) = matches.first else { throw .notFound }
    guard matches.count == 1 else { throw .ambiguousID }
    guard groupEnabled, workflow.isEnabled else { throw .disabled }
    guard !workflow.commands.contains(where: \.hasConflictingIdentity) else { throw .unsupported }

    return workflow
  }

  /// Validate nested manual runs against this one immutable file. A child can
  /// refer to variables already produced by its parent or an earlier child.
  func executionSupport(
    for workflow: ConfigurationDocument.Workflow,
  ) -> ConfigurationDocument.Workflow.ExecutionSupport {
    var variables: Set<String> = []
    return executionSupport(for: workflow, variables: &variables)
  }

  internal func executionSupport(
    for workflow: ConfigurationDocument.Workflow, variables: inout Set<String>,
  ) -> ConfigurationDocument.Workflow.ExecutionSupport {
    guard workflow.commands.contains(where: {
      switch $0.content {
      case .runWorkflow, .legacyUserMode: true
      default: false
      }
    }) else { return workflow.executionSupport(variables: &variables) { _, _ in nil } }

    typealias Workflow = ConfigurationDocument.Workflow
    let entries = configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.map { (workflow: $0, groupEnabled: group.isEnabled, configurationID: configuration.id) }
      }
    }
    let byID = Dictionary(grouping: entries) { $0.workflow.id }
    var modeIDsByConfiguration: [String: Set<String>]?
    var remainingCalls = 256
    func plan(_ current: Workflow, ancestors: Set<String>, variables: inout Set<String>) -> Workflow.ExecutionSupport {
      guard ancestors.count < 16, !ancestors.contains(current.id) else { return .unsupported }

      var modeOwner: (id: String, modeIDs: Set<String>)?
      let usesMode = current.commands.contains { if case .legacyUserMode = $0.content { true } else { false } }
      let matches = byID[current.id]
      if usesMode, matches?.count == 1, let configurationID = matches?.first?.configurationID {
        if modeIDsByConfiguration == nil { modeIDsByConfiguration = legacyUserModeIDs }
        if let modeIDs = modeIDsByConfiguration?[configurationID] {
          modeOwner = (configurationID, modeIDs)
        }
      }
      let path = ancestors.union([current.id])
      return current.executionSupport(
        variables: &variables, allowsLiteralInlineShell: ancestors.isEmpty, legacyUserModeOwner: modeOwner,
      ) { id, variables in
        guard remainingCalls > 0, let matches = byID[id], matches.count == 1, let target = matches.first,
              target.groupEnabled, target.workflow.isEnabled else { return nil }

        remainingCalls -= 1
        guard case let .steps(steps) = plan(target.workflow, ancestors: path, variables: &variables),
              !steps.contains(where: {
                if case .uiElement = $0 { return true }
                return false
              }) else { return nil }

        return steps
      }
    }
    return plan(workflow, ancestors: [], variables: &variables)
  }

  /// Describe effects the current Service supports after approval, without changing any settings.
  func activationReview() -> ActivationReview {
    let entries = activationReviewWorkflows()
    let activation = applicationActivation()
    return ActivationReview(
      runnableWorkflows: entries.runnable, keyboardOnlyWorkflows: entries.keyboardOnly,
      workflowsRequiringInlineShellApproval: entries.requiresShellApproval,
      legacyTriggerWorkflows: entries.legacy,
      applicationActivation: activation.flatMap { candidate in
        entries.runnable.contains(where: { $0.id == candidate.workflowID }) ? candidate : nil
      },
      keyboardActivations: resolveKeyboardActivations(keyboardCandidates(), activeModeID: nil, preview: true),
      keyboardSequenceActivations: keyboardSequenceActivations(),
    )
  }

  private struct ReviewEntries {
    var runnable: [ActivationReview.Workflow] = []
    var keyboardOnly: [ActivationReview.Workflow] = []
    var requiresShellApproval: [ActivationReview.Workflow] = []
    var legacy: [ActivationReview.Workflow] = []
  }

  private func activationReviewWorkflows() -> ReviewEntries {
    var entries = ReviewEntries()
    let counts = workflowIDCounts
    let activation = applicationActivation()
    for configuration in configurations {
      for group in configuration.groups {
        for workflow in group.workflows {
          let row = ActivationReview.Workflow(
            source: workflow, groupName: group.name, configurationName: configuration.name,
          )
          let enabled = group.isEnabled && workflow.isEnabled && !workflow.id.isEmpty && counts[workflow.id] == 1
          if enabled, !workflow.commands.contains(where: \.hasConflictingIdentity) {
            addReviewClassification(for: workflow, row: row, to: &entries)
          }
          let migrated = activation.map {
            $0.workflowID == workflow.id && (workflow.applicationCompanionActivation != nil
              || workflow.legacyApplicationTrigger?.bundle == $0.bundleIdentifier)
          } ?? false
          if (workflow.trigger != nil && !migrated && workflow.importedKeyboardRoute == nil)
            || workflow.keyboardShortcuts != nil { entries.legacy.append(row) }
        }
      }
    }
    return entries
  }

  private func addReviewClassification(
    for workflow: ConfigurationDocument.Workflow,
    row: ActivationReview.Workflow,
    to entries: inout ReviewEntries,
  ) {
    let route = workflow.importedKeyboardRoute
    let support = executionSupport(for: workflow)
    let requiresShell = !support.literalInlineShellCommandIDsRequiringApproval.isEmpty
    let bridged = route?.desktopFallback != nil || route?.dismissalBridgeDigest != nil || route?.menuNoticeDigest != nil
      || route?.focusBridge != nil || route?.spaceBridge != nil || route?.wrapperOpen?.usesBridge == true
    let keyboardOnly = route?.sheetHandoff != nil || route?.buttonPredicate != nil || route?.windowSwitcherDigest != nil
      || route?.navigationMacro != nil || (!support.isRunnable && (
        route?.generatedKeyboardSequence?.meta.notification != nil || route?.modeSwitch != nil
          || route?.replacementNotification != nil
      ))
    if route?.modeLaunch != nil {
      entries.keyboardOnly.append(row)
    } else if bridged {
      entries.keyboardOnly.append(row)
      if requiresShell { entries.requiresShellApproval.append(row) }
    } else if requiresShell {
      entries.requiresShellApproval.append(row)
    } else if keyboardOnly {
      entries.keyboardOnly.append(row)
    } else if support.isRunnable {
      entries.runnable.append(row)
    }
  }
}

extension ConfigurationDocument.CommandRow {
  func preservesSavedNotification(_ metadata: Command.Metadata, kind: String) -> Bool {
    guard let legacyPayload else { return true }

    // Older imports could decode an unknown option as nil. Check the retained bytes before dispatch.
    let data = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
          let meta = envelope[kind]?["meta"] as? [String: Any] else { return false }
    guard let option = meta["notification"], !(option is NSNull) else { return metadata.notification == nil }
    guard let saved = option as? String else { return false }

    return saved == metadata.notification?.rawValue
  }
}

extension Command.Metadata {
  var supportsSavedStatusOutput: Bool {
    delay.map { $0 >= 0 && $0 < Double(Int64.max) } ?? true
  }
}

extension Command.Open {
  func supportsSavedDestination(variables: @autoclosure () -> Set<String>) -> Bool {
    literalURL != nil || (!path.utf8.contains(0) && (
      !Command.ContextVariable.referenced(in: path).isEmpty || variables()
        .contains { !$0.isEmpty && path.contains("$" + $0) }
    ))
  }
}

extension Command.Script {
  var isSupportedAppleScriptFile: Bool {
    guard case .appleScript(.regular) = kind, case let .path(path) = source,
          !path.utf8.contains(0), path.lowercased().hasSuffix(".scpt"),
          path.hasPrefix("/") || path.hasPrefix("~/") else { return false }

    return true
  }

  var isSupportedInlineAppleScript: Bool {
    guard case .appleScript(.regular) = kind, case let .inline(source) = source else { return false }

    return ConfigurationFile.isValidInlineAppleScriptSource(source)
  }
}

extension Command.Mouse {
  var isSupportedSavedLeftClick: Bool {
    guard case let .click(.focused(anchor)) = kind else { return false }

    if case .custom = anchor { return false }

    return true
  }

  var isSupportedSavedClick: Bool {
    switch kind {
    case .click(.focused), .rightClick(.focused), .doubleClick(.focused):
      true
    }
  }
}

extension Command.MenuBar {
  var isSupportedSavedMenuPath: Bool {
    guard !tokens.isEmpty, application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true else {
      return false
    }

    return tokens.allSatisfy { token in
      switch token {
      case let .menuItem(name): Self.isValidMenuItemName(name)
      case let .menuItems(name, fallback):
        Self.isValidMenuItemName(name) && Self.isValidMenuItemName(fallback)
      }
    }
  }
}
