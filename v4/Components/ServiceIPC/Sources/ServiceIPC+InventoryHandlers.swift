extension ServiceIPC {
  struct InventoryHandlers: Sendable {
    typealias Execution = Server.Execution
    let listWindows: Server.ListWindows?
    let listDisplays: Server.ListDisplays?
    let listSpaces: Server.ListSpaces?
    let queryDisplay: Server.QueryDisplay?
    let querySpaces: Server.QuerySpaces?
    let queryWindows: Server.QueryWindows?
    let queryWindowDetails: Server.QueryWindowDetails?
    let queryDisplayOwner: Server.QueryDisplayOwner?
    let querySpacesForWindow: Server.QuerySpacesForWindow?
    let projectInventory: Server.ProjectInventory?
    let currentDisplay: Server.ListDisplays?
    let currentSpace: Server.ListSpaces?
    let currentWindow: (@Sendable () async throws(Failure) -> WindowList)?
    let displayAtIndex: (@Sendable (UInt32) async throws(Failure) -> DisplayList)?
    let spaceAtIndex: (@Sendable (UInt32) async throws(Failure) -> SpaceList)?
    let displayOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> DisplayList)?
    let spaceOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> SpaceList)?
    let displayPosition: (@Sendable (DisplayPosition) async throws(Failure) -> DisplayList)?
    let spaceMouse: Server.ListSpaces?
    let windowMouse: (@Sendable () async throws(Failure) -> WindowList)?

    func inventory(_ request: Request, method: Method) throws(Failure) -> Execution {
      switch method {
      case .windowList:
        try windows(request)
      case .displayGet:
        try display(request)
      case .displayListOnSpace, .displayListOnWindow:
        try owner(request)
      case .spaceGet, .spaceListOnDisplay:
        try spaces(request)
      case .spaceListForWindow:
        try windowSpaces(request)
      case .windowGet, .windowListOnDisplay, .windowListOnSpace:
        try window(request)
      default: throw .invalidRequest
      }
    }

    func projected(
      _ request: Request,
      method: Method,
      windowFields: [WindowField]?,
      projection: InventoryProjectionRequest?,
    ) throws(Failure) -> Execution {
      switch method {
      case .windowDetails:
        guard let id = request.windowID, id != 0, let fields = windowFields else { throw .invalidRequest }
        guard let queryWindowDetails else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let details = try await queryWindowDetails(id, fields)
          guard details.matches(id, requestedFields: fields) else { throw .invalidResponse }

          return .windowDetails(details)
        }
      case .inventoryProject:
        guard let projection else { throw .invalidRequest }
        guard let projectInventory else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let result = try await projectInventory(projection.query, projection.fields)
          guard result.matches(projection.query, fields: projection.fields) else { throw .invalidResponse }

          return .inventoryProjection(result)
        }
      default: throw .invalidRequest
      }
    }

    func current(_ method: Method) throws(Failure) -> Execution {
      switch method {
      case .displayCurrent:
        guard let currentDisplay else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .displayList(currentDisplay()) }
      case .spaceCurrent:
        guard let currentSpace else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .spaceList(currentSpace()) }
      case .windowCurrent:
        guard let currentWindow else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .windowList(currentWindow()) }
      case .spaceMouse:
        return try pointerSpace()
      case .windowMouse:
        return try pointerWindow()
      default: throw .invalidRequest
      }
    }

    func selected(_ request: Request, method: Method, selector: String?) throws(Failure) -> Execution {
      switch method {
      case .displayAtIndex:
        try indexedDisplay(request)
      case .spaceAtIndex:
        try indexedSpace(request)
      case .displayOrdered:
        try orderedDisplay(selector)
      case .spaceOrdered:
        try orderedSpace(selector)
      case .displayPosition:
        try position(selector)
      default: throw .invalidRequest
      }
    }

    private func windows(_ request: Request) throws(Failure) -> Execution {
      guard let listWindows else { throw .unsupportedMethod }
      guard let scope = request.windowScope, request.workflowID == nil,
            request.commandID == nil, request.commandArgument == nil else { throw .invalidRequest }

      return { () async throws(Failure) in try await .windowList(listWindows(scope)) }
    }

    private func display(_ request: Request) throws(Failure) -> Execution {
      guard let id = request.displayID, id != 0 else { throw .invalidRequest }
      guard let queryDisplay else { throw .unsupportedMethod }

      return { () async throws(Failure) in try await .displayList(queryDisplay(id)) }
    }

    private func owner(_ request: Request) throws(Failure) -> Execution {
      let selector: DisplayOwnerSelector
      switch (request.spaceID, request.windowID) {
      case let (id?, nil) where id != 0: selector = .space(id)
      case let (nil, id?) where id != 0: selector = .window(id)
      default: throw .invalidRequest
      }
      guard let queryDisplayOwner else { throw .unsupportedMethod }

      return { () async throws(Failure) in try await .displayList(queryDisplayOwner(selector)) }
    }

    private func spaces(_ request: Request) throws(Failure) -> Execution {
      let selector: SpaceSelector
      switch (request.spaceID, request.displayID) {
      case let (id?, nil) where id != 0: selector = .id(id)
      case let (nil, id?) where id != 0: selector = .display(id)
      default: throw .invalidRequest
      }
      guard let querySpaces else { throw .unsupportedMethod }

      return { () async throws(Failure) in try await .spaceList(querySpaces(selector)) }
    }

    private func windowSpaces(_ request: Request) throws(Failure) -> Execution {
      guard let id = request.windowID, id != 0 else { throw .invalidRequest }
      guard let querySpacesForWindow else { throw .unsupportedMethod }

      return { () async throws(Failure) in try await .spaceList(querySpacesForWindow(id)) }
    }

    private func window(_ request: Request) throws(Failure) -> Execution {
      let selector: WindowSelector
      switch (request.windowID, request.displayID, request.spaceID) {
      case let (id?, nil, nil) where id != 0: selector = .id(id)
      case let (nil, id?, nil) where id != 0: selector = .display(id)
      case let (nil, nil, id?) where id != 0: selector = .space(id)
      default: throw .invalidRequest
      }
      guard let queryWindows else { throw .unsupportedMethod }

      return { () async throws(Failure) in try await .windowList(queryWindows(selector)) }
    }

    private func indexedDisplay(_ request: Request) throws(Failure) -> Execution {
      guard let index = request.index, index > 0 else { throw .invalidRequest }
      guard let displayAtIndex else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let displays = try await displayAtIndex(index)
        guard displays.isValidSingleResult else { throw .invalidResponse }

        return .displayList(displays)
      }
    }

    private func indexedSpace(_ request: Request) throws(Failure) -> Execution {
      guard let index = request.index, index > 0 else { throw .invalidRequest }
      guard let spaceAtIndex else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let spaces = try await spaceAtIndex(index)
        guard spaces.isValidSingleResult else { throw .invalidResponse }

        return .spaceList(spaces)
      }
    }

    private func orderedDisplay(_ selector: String?) throws(Failure) -> Execution {
      guard let selector, let orderedSelector = OrderedSelector(rawValue: selector) else { throw .invalidRequest }
      guard let displayOrdered else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let displays = try await displayOrdered(orderedSelector)
        guard displays.isValidSingleResult else { throw .invalidResponse }

        return .displayList(displays)
      }
    }

    private func orderedSpace(_ selector: String?) throws(Failure) -> Execution {
      guard let selector, let orderedSelector = OrderedSelector(rawValue: selector) else { throw .invalidRequest }
      guard let spaceOrdered else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let spaces = try await spaceOrdered(orderedSelector)
        guard spaces.isValidSingleResult else { throw .invalidResponse }

        return .spaceList(spaces)
      }
    }

    private func position(_ selector: String?) throws(Failure) -> Execution {
      guard let selector, let position = DisplayPosition(rawValue: selector) else { throw .invalidRequest }
      guard let displayPosition else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let displays = try await displayPosition(position)
        guard displays.isValidSingleResult else { throw .invalidResponse }

        return .displayList(displays)
      }
    }

    private func pointerSpace() throws(Failure) -> Execution {
      guard let spaceMouse else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let spaces = try await spaceMouse()
        guard spaces.isValidSingleResult else { throw .invalidResponse }

        return .spaceList(spaces)
      }
    }

    private func pointerWindow() throws(Failure) -> Execution {
      guard let windowMouse else { throw .unsupportedMethod }

      return { () async throws(Failure) in
        let windows = try await windowMouse()
        guard windows.isValidPointerResult else { throw .invalidResponse }

        return .windowList(windows)
      }
    }
  }
}
