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
    fileprivate let source: Data?
    public let document: ConfigurationDocument
  }

  public enum SaveError: LocalizedError, Equatable {
    case invalidName
    case invalidGroupName
    case workflowNotFound
    case unsupportedWorkflowDuplication
    case workflowReferenced([String])
    case commandNotFound
    case groupNotFound
    case unsupportedWindowTiling
    case unsupportedWindowManagement
    case unsupportedWindowFocus
    case unsupportedTextCommand
    case invalidCommandText
    case unsupportedOpenCommand
    case unsupportedOpenAppCommand
    case invalidOpenDestination
    case invalidOpenApplication
    case unsupportedMenuBarCommand
    case invalidMenuBarPath
    case unsupportedInputSourceCommand
    case invalidInputSource
    case unsupportedWorkflowCall
    case invalidWorkflowCallTarget
    case workflowCallCycle
    case unsupportedRunShortcut
    case invalidShortcutIdentifier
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
    case readOnlyLocation
    case conflict
    case coordinationFailed

    public var errorDescription: String? {
      switch self {
      case .invalidName: "Enter a workflow name."
      case .invalidGroupName: "Enter a group name."
      case .workflowNotFound: "The workflow could not be identified uniquely."
      case .unsupportedWorkflowDuplication: "The workflow contains data that cannot be safely duplicated."
      case let .workflowReferenced(callers):
        "Remove the Run Workflow references in these workflows before deleting:\n\(callers.joined(separator: "\n"))"
      case .commandNotFound: "The command could not be identified uniquely."
      case .groupNotFound: "The workflow group could not be identified uniquely."
      case .unsupportedWindowTiling: "This Window Tiling command cannot be safely edited."
      case .unsupportedWindowManagement: "This Window Management command cannot be safely edited."
      case .unsupportedWindowFocus: "Only supported Window Focus commands can be edited."
      case .unsupportedTextCommand: "The Text command could not be identified uniquely."
      case .invalidCommandText: "Enter nonempty text within the limits of the command’s insertion mode."
      case .unsupportedOpenCommand: "This Open command cannot be safely edited."
      case .unsupportedOpenAppCommand: "This Open App command cannot be safely edited."
      case .invalidOpenDestination: "Enter an HTTP(S) URL or a local file or folder path."
      case .invalidOpenApplication: "Choose an application with a valid bundle identifier."
      case .unsupportedMenuBarCommand: "This Menu Bar command cannot be safely edited."
      case .invalidMenuBarPath: "Enter at least one nonblank menu item and choose a valid application target."
      case .unsupportedInputSourceCommand: "Only supported Input Source commands can be edited."
      case .invalidInputSource: "Choose a valid input source."
      case .unsupportedWorkflowCall: "The Run Workflow command could not be identified uniquely."
      case .invalidWorkflowCallTarget: "Choose a saved workflow with a unique ID."
      case .workflowCallCycle: "This target would create or reach a cycle of workflow calls."
      case .unsupportedRunShortcut: "This Run Shortcut command cannot be safely edited."
      case .invalidShortcutIdentifier: "Choose a shortcut with a valid UUID."
      case .unsupportedKeyboardShortcut: "This workflow does not support an editable keyboard shortcut."
      case .invalidKeyboardShortcut: "Choose a key and at least one modifier other than Shift."
      case .unsupportedKeyboardSequence: "This workflow does not support an editable chord chain."
      case .invalidKeyboardSequence:
        "Choose 2–32 valid chords. The first needs Control, Option, Command, or Fn. Use an exact bundle ID for app scope; suppression requires one."
      case .unsupportedSentKeystrokes: "This Keyboard Sequence command cannot be safely edited."
      case .invalidSentKeystrokes: "Choose 1–32 valid keystrokes to send."
      case .keyboardShortcutConflict: "This shortcut conflicts with another keyboard route."
      case .unsupportedSource: "The configuration contains data that cannot be safely rewritten."
      case .importRequired: "Import the legacy configuration before editing it."
      case .importDestinationExists: "A v4 configuration already exists. Import will not overwrite it."
      case .readOnlyLocation: "Only the default v4 workflow file can be edited."
      case .conflict: "The configuration changed on disk. Review the latest configuration before saving again."
      case .coordinationFailed: "The configuration file could not be coordinated for saving."
      }
    }
  }

  public static func prepareActivationApproval(in snapshot: ConfigurationDocument) async throws -> Edit {
    try await prepareEdit(in: snapshot) { $0.requiresActivationReview = false }
  }

  @concurrent public static func prepareEdit(
    in snapshot: ConfigurationDocument, update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws -> Edit {
    guard var file = snapshot.file else { throw SaveError.importRequired }

    let baseline = try editableBytes(in: snapshot, file: file)
    try update(&file)
    let bytes = try file.encoded()
    if bytes == baseline {
      return Edit(source: snapshot.source, document: snapshot)
    }
    return try Edit(source: snapshot.source, document: ConfigurationReader.parse(bytes))
  }

  public static func isEditable(_ snapshot: ConfigurationDocument) -> Bool {
    guard let file = snapshot.file else { return false }

    return (try? editableBytes(in: snapshot, file: file)) != nil
  }

  private static func editableBytes(in snapshot: ConfigurationDocument, file: ConfigurationFile) throws -> Data {
    let baseline = try file.encoded()
    guard try canRoundTrip(snapshot.source, as: baseline) else {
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
    guard location.isDefault else { throw SaveError.readOnlyLocation }

    do {
      try FileSystem.RevisionedFile.save(edit.document.source, replacing: edit.source, at: location.url)
    } catch let error as FileSystem.RevisionedFile.Failure {
      switch error {
      case .conflict: throw SaveError.conflict
      case .readOnly: throw SaveError.readOnlyLocation
      case .coordinationFailed: throw SaveError.coordinationFailed
      }
    }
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
