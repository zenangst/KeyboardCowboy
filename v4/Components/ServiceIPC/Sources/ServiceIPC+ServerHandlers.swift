import Foundation

extension ServiceIPC {
  struct ServerHandlers: Sendable {
    typealias Execution = Server.Execution
    let workflowList: @Sendable () -> WorkflowList?
    let runWorkflow: Server.RunWorkflow?
    let runEditorWorkflow: Server.RunEditorWorkflow?
    let runCommand: Server.RunCommand?
    let queries: InventoryHandlers
    let status: @Sendable () -> Status

    private func expectedKeys(_ request: Request, method: Method) -> Set<String> {
      // Codable ignores unknown keys and treats null as missing. Require the exact request fields.
      var expectedKeys: Set = ["protocolVersion", "requestID", "method"]
      // Leave required values and unsupported-method precedence to execution(for:).
      switch method {
      case .commandRun, .commandRunTracked, .commandRunInApp, .commandRunInAppTracked,
           .commandRunWithOutput, .commandRunWithOutputTracked, .commandRunDetached:
        if request.commandID != nil { expectedKeys.insert("commandID") }
        if request.commandArgument != nil { expectedKeys.insert("commandArgument") }
        if request.applicationBundleID != nil { expectedKeys.insert("applicationBundleID") }
      case .workflowRun, .workflowRunTracked, .workflowRunDetached, .editorWorkflowRun:
        if request.workflowID != nil { expectedKeys.insert("workflowID") }
        if request.configurationDigest != nil { expectedKeys.insert("configurationDigest") }
      case .runStatus, .runCancel: expectedKeys.insert("runID")
      case .windowList: expectedKeys.insert("windowScope")
      default: break
      }
      return expectedKeys
    }

    private func selection(_ request: Request, method: Method, bytes: Data) throws(Failure) -> Selection {
      var windowFields: [WindowField]?
      var selector: String?
      if method != .inventoryProject {
        var expectedKeys = expectedKeys(request, method: method)
        if let selectorID = method.selectorIDField { expectedKeys.insert(selectorID) }
        if method.isIndexQuery { expectedKeys.insert("index") }
        let hasSelector = method.isOrderedQuery || method == .displayPosition
        if hasSelector { expectedKeys.insert("selector") }
        if method == .windowDetails { expectedKeys.insert("fields") }
        guard let fields = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              Set(fields.keys) == expectedKeys else { throw .invalidRequest }

        if hasSelector { selector = fields["selector"] as? String }
        if method == .windowDetails {
          guard let names = fields["fields"] as? [String] else { throw .invalidRequest }

          let selection = names.compactMap(WindowField.init(rawValue:))
          guard selection.count == names.count, WindowField.isValidSelection(selection)
          else { throw .invalidRequest }

          windowFields = selection
        }
      }
      let projection = method == .inventoryProject ? try InventoryProjectionRequest.validated(from: bytes) : nil
      return Selection(windowFields: windowFields, selector: selector, projection: projection)
    }

    private struct Selection {
      let windowFields: [WindowField]?
      let selector: String?
      let projection: InventoryProjectionRequest?
    }

    func execution(for request: Request, method: Method, bytes: Data) throws(Failure) -> Execution? {
      let selection = try selection(request, method: method, bytes: bytes)
      guard method == .windowList || request.windowScope == nil, method.isRunLookup == (request.runID != nil),
            method.requiresApplicationBundleID || method == .commandRunDetached || request.applicationBundleID == nil,
            method
              .selectorIDField != nil ||
              (request.displayID == nil && request.spaceID == nil && request.windowID == nil),
            method.isIndexQuery || request.index == nil,
            method == .editorWorkflowRun || request.configurationDigest == nil else { throw .invalidRequest }

      switch method {
      case .editorWorkflowRun, .workflowRun, .workflowRunTracked, .workflowRunDetached:
        return try workflow(request, method: method)
      case .commandRun, .commandRunInApp, .commandRunWithOutput, .commandRunTracked, .commandRunInAppTracked,
           .commandRunWithOutputTracked, .commandRunDetached:
        return try command(request, method: method)
      case .windowList, .displayGet, .displayListOnSpace, .displayListOnWindow, .spaceGet, .spaceListOnDisplay,
           .spaceListForWindow, .windowGet, .windowListOnDisplay, .windowListOnSpace:
        return try queries.inventory(request, method: method)
      case .windowDetails, .inventoryProject:
        return try queries.projected(
          request,
          method: method,
          windowFields: selection.windowFields,
          projection: selection.projection,
        )
      case .displayCurrent, .spaceCurrent, .windowCurrent, .spaceMouse, .windowMouse:
        return try queries.current(method)
      case .displayAtIndex, .spaceAtIndex, .displayOrdered, .spaceOrdered, .displayPosition:
        return try queries.selected(request, method: method, selector: selection.selector)
      case .displayList, .spaceList, .status, .workflowList, .commandList, .runStatus, .runCancel:
        return try listing(request, method: method)
      }
    }

    private func command(_ request: Request, method: Method) throws(Failure) -> Execution {
      guard let runCommand else { throw .unsupportedMethod }
      guard let id = request.commandID, !id.isEmpty, request.workflowID == nil else { throw .invalidRequest }
      guard let command = CommandID(rawValue: id) else { throw .commandNotFound }

      let argument = request.commandArgument
      guard command.acceptsArgument(argument),
            argument.map({ !$0.isEmpty && $0.utf8.count <= 2048 && !$0.utf8.contains(0) }) ?? true
      else { throw .invalidRequest }

      let bundleID = request.applicationBundleID
      let includeOutput = method.includesCommandOutput
      guard !includeOutput || command == .runShortcut else { throw .invalidRequest }

      if method.requiresApplicationBundleID || bundleID != nil {
        guard command.supportsApplicationBundleID, let bundleID, !bundleID.isEmpty,
              bundleID.utf8.count <= 255, !bundleID.utf8.contains(0) else { throw .invalidRequest }
      }

      return { () async throws(Failure) in
        try await .command(runCommand(command, argument, bundleID, includeOutput))
      }
    }

    private func listing(_ request: Request, method: Method) throws(Failure) -> Execution? {
      guard request.workflowID == nil, request.commandID == nil, request.commandArgument == nil
      else { throw .invalidRequest }

      switch method {
      case .displayList:
        guard let listDisplays = queries.listDisplays else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .displayList(listDisplays()) }
      case .spaceList:
        guard let listSpaces = queries.listSpaces else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .spaceList(listSpaces()) }
      default:
        return nil
      }
    }

    private func workflow(_ request: Request, method: Method) throws(Failure) -> Execution {
      switch method {
      case .editorWorkflowRun:
        guard let runEditorWorkflow else { throw .unsupportedMethod }
        guard let id = request.workflowID, !id.isEmpty, let digest = request.configurationDigest, digest.count == 32,
              request.commandID == nil, request.commandArgument == nil else { throw .invalidRequest }

        return { () async throws(Failure) in try await .workflow(runEditorWorkflow(id, digest)) }
      case .workflowRun, .workflowRunTracked, .workflowRunDetached:
        guard let runWorkflow else { throw .unsupportedMethod }
        guard let id = request.workflowID, !id.isEmpty, request.commandID == nil, request.commandArgument == nil
        else { throw .invalidRequest }

        return { () async throws(Failure) in try await .workflow(runWorkflow(id)) }
      default: throw .invalidRequest
      }
    }
  }
}
