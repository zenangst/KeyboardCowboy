import FileSystem
import Foundation

public enum ConfigurationWriter {
  public struct WorkflowAddress: Hashable, Sendable {
    public let configurationID: String
    public let groupID: String
    public let workflowID: String

    public init(configurationID: String, groupID: String, workflowID: String) {
      self.configurationID = configurationID
      self.groupID = groupID
      self.workflowID = workflowID
    }
  }

  public struct Edit: Sendable {
    let source: Data?
    public let document: ConfigurationDocument
    fileprivate var allowsReceiptRebinding = true
  }

  public enum SaveError: LocalizedError, Equatable {
    case invalidName
    case invalidGroupName
    case invalidGroupRule
    case workflowNotFound
    case unsupportedWorkflowDuplication
    case workflowReferenced([String])
    case commandNotFound
    case groupNotFound
    case unsupportedWindowTiling
    case unsupportedWindowTidy
    case invalidWindowTidyRules
    case unsupportedWindowManagement
    case unsupportedWindowSystem
    case unsupportedWindowFocus
    case unsupportedMouseClick
    case unsupportedTextCommand
    case invalidCommandText
    case unsupportedOpenCommand
    case unsupportedOpenAppCommand
    case unsupportedApplicationCommand
    case unsupportedKeyboardPeek
    case invalidKeyboardPeekTarget
    case invalidKeyboardPeekModifiers
    case invalidOpenAppModifiers
    case invalidOpenDestination
    case invalidOpenApplication
    case unsupportedMenuBarCommand
    case invalidMenuBarPath
    case unsupportedUIElementButton
    case invalidUIElementMatch
    case uiElementRequiresEmptyWorkflow
    case unsupportedInputSourceCommand
    case invalidInputSource
    case unsupportedWorkflowCall
    case invalidWorkflowCallTarget
    case workflowCallCycle
    case repeatLastWorkflowRequiresEmptyWorkflow
    case unsupportedRunShortcut
    case invalidShortcutIdentifier
    case unsupportedInlineAppleScript
    case invalidInlineAppleScriptSource
    case unsupportedKeyboardShortcut
    case invalidKeyboardShortcut
    case unsupportedKeyboardSequence
    case invalidKeyboardSequence
    case unsupportedSentKeystrokes
    case invalidSentKeystrokes
    case keyboardShortcutConflict
    case unsupportedSource
    case importRequired
    case importDestinationExists
    case importReaderUnavailable
    case readOnlyLocation
    case conflict
    case coordinationFailed

    public var errorDescription: String? {
      switch self {
      case .commandNotFound: "The command could not be identified uniquely."
      case .conflict: "The configuration changed on disk. Review the latest configuration before saving again."
      case .coordinationFailed: "The configuration file could not be coordinated for saving."
      case .groupNotFound: "The workflow group could not be identified uniquely."
      case .importDestinationExists: "A v4 configuration already exists. Import will not overwrite it."
      case .importRequired: "Import the legacy configuration before editing it."
      case .importReaderUnavailable: "Import requires a compatible running Service with first import enabled."
      case .invalidCommandText: "Enter nonempty text within the limits of the command’s insertion mode."
      case .invalidGroupName: "Enter a group name."
      case .invalidGroupRule: "Enter distinct application bundle IDs, such as com.apple.TextEdit."
      case .invalidInputSource: "Choose a valid input source."
      case .invalidInlineAppleScriptSource: "Enter nonblank AppleScript source without null characters."
      case .invalidKeyboardSequence: """
        Choose two distinct keys for a held leader, or 2–32 chords starting with Control, Option, Command, or Fn. \
        Use an exact bundle ID for app scope.
        """
      case .invalidKeyboardShortcut: "Choose a key and at least one modifier other than Shift."
      case .invalidMenuBarPath: "Enter at least one nonblank menu item and choose a valid application target."
      case .invalidName: "Enter a workflow name."
      case .invalidOpenAppModifiers: "Switch Space cannot be combined with Open in Background or Hide on Open."
      case .invalidOpenApplication: "Choose an application with a valid bundle identifier."
      case .invalidOpenDestination: """
        Enter an HTTP(S) URL, local file or folder path, or a destination using a context variable or earlier command \
        output.
        """
      case .invalidSentKeystrokes: "Choose 1–32 valid keystrokes to send."
      case .invalidShortcutIdentifier: "Choose a shortcut with a valid UUID."
      case .invalidUIElementMatch:
        "Enter a nonblank button title, Accessibility identifier, or Accessibility description without null characters."
      case .invalidWorkflowCallTarget: "Choose a saved workflow with a unique ID."
      case .keyboardShortcutConflict: "This shortcut conflicts with another keyboard route."
      case .readOnlyLocation: "Only the default v4 workflow file can be edited."
      case .repeatLastWorkflowRequiresEmptyWorkflow: """
        Repeat Last Workflow must be the only saved command. Remove all existing commands, including disabled or \
        unsupported ones.
        """
      case .uiElementRequiresEmptyWorkflow: "Only button presses can share a workflow with another UI element."
      case .unsupportedInputSourceCommand: "Only supported Input Source commands can be edited."
      case .unsupportedInlineAppleScript: "This script cannot be safely edited as inline AppleScript."
      case .unsupportedKeyboardSequence: "This workflow does not support an editable chord chain."
      case .unsupportedKeyboardShortcut: "This workflow does not support an editable keyboard shortcut."
      case .unsupportedMenuBarCommand: "This Menu Bar command cannot be safely edited."
      case .unsupportedMouseClick: "Only a left click at a supported focused-window position can be saved or edited."
      case .unsupportedOpenAppCommand: "This Open App command cannot be safely edited."
      case .unsupportedApplicationCommand: "This application command cannot be safely saved."
      case .unsupportedKeyboardPeek:
        "Peek needs an available keyboard shortcut and must be the only enabled command."
      case .invalidKeyboardPeekTarget:
        "Choose an application with a valid bundle identifier other than the Keyboard Cowboy Service."
      case .invalidKeyboardPeekModifiers:
        "Peek only supports opening an app if it isn’t running and waiting for it to launch."
      case .unsupportedOpenCommand: "This Open command cannot be safely edited."
      case .unsupportedRunShortcut: "This Run Shortcut command cannot be safely edited."
      case .unsupportedSentKeystrokes: "This Keyboard Sequence command cannot be safely edited."
      case .unsupportedSource: "The configuration contains data that cannot be safely rewritten."
      case .unsupportedTextCommand: "The Text command could not be identified uniquely."
      case .unsupportedUIElementButton: "Edit a standalone UI element or a sequence of button presses."
      case .unsupportedWindowFocus: "Only supported Window Focus commands can be edited."
      case .unsupportedWindowManagement: "This Window Management command cannot be safely edited."
      case .unsupportedWindowSystem: "This Window System command cannot be safely edited."
      case .unsupportedWindowTiling: "This Window Tiling command cannot be safely edited."
      case .unsupportedWindowTidy: "This Tidy Windows command cannot be safely edited."
      case .invalidWindowTidyRules: "Choose an application and a supported tiling action for every Tidy Windows rule."
      case .unsupportedWorkflowCall: "The Run Workflow command could not be identified uniquely."
      case .unsupportedWorkflowDuplication: "The workflow contains data that cannot be safely duplicated."
      case .workflowCallCycle: "This target would create or reach a cycle of workflow calls."
      case .workflowNotFound: "The workflow could not be identified uniquely."
      case let .workflowReferenced(callers):
        "Remove the Run Workflow references in these workflows before deleting:\n\(callers.joined(separator: "\n"))"
      }
    }
  }

  public static func prepareActivationApproval(in snapshot: ConfigurationDocument) async throws -> Edit {
    guard let file = snapshot.file else { throw SaveError.importRequired }

    _ = try editableBytes(in: snapshot, file: file)
    guard file.requiresActivationReview else {
      return Edit(source: snapshot.source, document: snapshot)
    }
    guard let approved = LegacyJSONSource.replacingTopLevelBoolean(
      "requiresActivationReview", with: false, in: snapshot.source,
    )
    else { throw SaveError.unsupportedSource }

    return try Edit(
      source: snapshot.source, document: ConfigurationReader.parse(approved), allowsReceiptRebinding: false,
    )
  }

  @concurrent public static func prepareEdit(
    in snapshot: ConfigurationDocument, update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws -> Edit {
    guard var file = snapshot.file else { throw SaveError.importRequired }

    let baseline = try editableBytes(in: snapshot, file: file)
    let workspaceEvidence = try file.workspaceEvidenceRecords()
    try update(&file)
    try file.discardStaleManualInvocationReviews()
    guard try file.workspaceEvidenceRecords() == workspaceEvidence else { throw SaveError.unsupportedSource }

    let bytes = try file.encoded()
    if bytes == baseline {
      if let upgraded = snapshot.upgradedSource {
        return try Edit(source: snapshot.source, document: ConfigurationReader.parse(upgraded))
      }
      return Edit(source: snapshot.source, document: snapshot)
    }
    let removesActivationGate = snapshot.file?.requiresActivationReview == true && !file.requiresActivationReview
    return try Edit(
      source: snapshot.source, document: ConfigurationReader.parse(bytes),
      allowsReceiptRebinding: !removesActivationGate,
    )
  }

  public static func isEditable(_ snapshot: ConfigurationDocument) -> Bool {
    guard let file = snapshot.file else { return false }

    return (try? editableBytes(in: snapshot, file: file)) != nil
  }

  private static func editableBytes(in snapshot: ConfigurationDocument, file: ConfigurationFile) throws -> Data {
    let baseline = try file.encoded()
    guard try canRoundTrip(snapshot.upgradedSource ?? snapshot.source, as: baseline) else {
      throw SaveError.unsupportedSource
    }

    return baseline
  }

  /// Codable ignores unknown keys, and normalizing JSON can collapse duplicate keys.
  static func canRoundTrip(_ source: Data, as encoded: Data) throws -> Bool {
    try LegacyJSONSource.hasUniqueObjectKeys(in: source) && normalizedJSON(source) == normalizedJSON(encoded)
  }

  private static func normalizedJSON(_ data: Data) throws -> Data {
    try JSONSerialization.data(withJSONObject: ConfigurationReader.jsonObject(data), options: [.sortedKeys])
  }

  /// Compare the original bytes (or expected absence) inside the coordinated write.
  public static func save(_ edit: Edit, at location: ConfigurationLocation) throws {
    try save(edit, at: location, checking: [:])
  }

  static func save(_ edit: Edit, at location: ConfigurationLocation, checking revisions: [URL: Data?]) throws {
    #if PRIVATE_ACCEPTANCE
    guard location.allowsPrivateEditing, edit.source != nil,
          edit.document.file?.schemaVersion == ConfigurationFile.nativeVersion,
          edit.document.file?.requiresActivationReview == true else { throw SaveError.readOnlyLocation }

    #else
    guard location.isDefault else { throw SaveError.readOnlyLocation }

    #endif

    let checkedRevisions = try revisions.isEmpty && !edit.canRebindReceipts && location.isDefault
      ? activationStoreRevisions(at: location) : revisions
    do {
      if checkedRevisions.isEmpty {
        try FileSystem.RevisionedFile.save(edit.document.source, replacing: edit.source, at: location.url)
      } else {
        try FileSystem.RevisionedFile.save(
          edit.document.source, replacing: edit.source, at: editorCheckedURL(location.url), checking: checkedRevisions,
        )
      }
    } catch let error as FileSystem.RevisionedFile.Failure {
      switch error {
      case .conflict: throw SaveError.conflict
      case .readOnly: throw SaveError.readOnlyLocation
      case .coordinationFailed: throw SaveError.coordinationFailed
      }
    }
  }

  private static func activationStoreRevisions(at location: ConfigurationLocation) throws -> [URL: Data?] {
    let manual = try InlineShellApproval.EditorStore(
      at: InlineShellApproval.manualApprovalURL(at: location), read: true,
    )
    let keyboard = try InlineShellApproval.EditorStore(
      at: InlineShellApproval.keyboardApprovalURL(at: location), read: true,
    )
    // A raw activation edit can recreate exact bytes from before activation was withheld.
    guard !manual.hasDurableEntries, !keyboard.hasDurableEntries else { throw SaveError.conflict }

    return [editorCheckedURL(manual.url): manual.revision, editorCheckedURL(keyboard.url): keyboard.revision]
  }

  // Foundation's temporary directory can use the system /var alias. Never resolve workflow-owned symlinks.
  static func editorCheckedURL(_ url: URL) -> URL {
    let path = url.path
    guard path.hasPrefix("/var/"),
          (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var")) == "private/var" else { return url }

    return URL(filePath: "/private" + path)
  }
}

extension ConfigurationWriter.Edit {
  var canRebindReceipts: Bool { allowsReceiptRebinding }
  func replacingDocument(with document: ConfigurationDocument) -> Self {
    Self(source: source, document: document, allowsReceiptRebinding: allowsReceiptRebinding)
  }
}

public extension ConfigurationWriter {
  struct WorkflowAddition: Sendable {
    public let edit: Edit
    public let address: WorkflowAddress
  }

  /// `nil` means no owned configuration file was observed at the destination.
  @concurrent static func prepareNextWindowWorkflow(
    in snapshot: ConfigurationDocument?, configurationID: String?, groupID: String?,
  ) async throws -> WorkflowAddition {
    let workflow = ConfigurationDocument.Workflow.nextWindow
    if let snapshot {
      let targetConfigurationID = configurationID ?? UUID().uuidString
      let targetGroupID = groupID ?? UUID().uuidString
      let address = WorkflowAddress(
        configurationID: targetConfigurationID, groupID: targetGroupID, workflowID: workflow.id,
      )
      let edit = try await prepareEdit(in: snapshot) { file in
        try file.appendWorkflow(
          workflow, at: address, createConfiguration: configurationID == nil, createGroup: groupID == nil,
        )
      }
      return WorkflowAddition(edit: edit, address: address)
    }

    let address = WorkflowAddress(
      configurationID: UUID().uuidString, groupID: UUID().uuidString, workflowID: workflow.id,
    )
    var file = ConfigurationFile(configurations: [])
    try file.appendWorkflow(workflow, at: address, createConfiguration: true, createGroup: true)
    let document = try ConfigurationReader.parse(file.encoded())
    return WorkflowAddition(edit: Edit(source: nil, document: document), address: address)
  }
}
