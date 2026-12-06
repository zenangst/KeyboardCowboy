import AccessibilitySystem
import AppKit
import ApplicationCatalog
import ApplicationServices
import Commands
import Configuration
import HostInput
import HostOpen
import MachPortSystem
import OSLog
import ServiceIPC
import ShortcutsFeature
import Spaces
import SystemFeature
import WorkflowRuntime
import WorkspacesFeature

@MainActor
final class ServiceRunner {
  private enum Action: Sendable {
    case focus(Command.WindowFocus.Kind), tiling(Command.WindowTiling.Kind), management(Command.WindowManagement.Kind)
    case tidy(Command.WindowTidy), bulk(Command.WindowSystem.Kind), keyboardSequence(Command.KeyboardSequence)
    case open(Command.Open), openDestination(URL, applicationBundleID: String?)
    case application(Command.Application.Action, bundleID: String, modifiers: Set<Command.Application.Modifier> = [])
    case appFocus(Command.AppFocus)
    case workspace(Workspaces.SavedWorkspace)
    case assignWorkspace(String)
    case moveWorkspace(Workspaces.SavedWorkspace)
    case workspaceHide([Command.Application], protectedIDs: Set<String>, target: RunState.Target)
    case previousWorkspace
    case text(Command.Text.Insertion)
    case shortcut(Command.Shortcut, captureOutput: Bool = false)
    case space(Spaces.Navigation)
    case moveWindowToDesktop(Int)
    case dismissNotification
    case lastFocusedWindow(acrossSpaces: Bool)
    indirect case runWorkflow(String, steps: [WorkflowRuntime.Step<Action>])

    var needsAccessibility: Bool {
      switch self {
      case .open: !contextReferences.isEmpty
      case .openDestination, .application, .shortcut, .workspaceHide, .assignWorkspace, .previousWorkspace: false
      case .workspace(let workspace), .moveWorkspace(let workspace): workspace.tiling != nil
      case .appFocus(let command): command.tiling != nil
      case .runWorkflow(_, let steps): steps.contains { $0.payload.needsAccessibility }
      default: true
      }
    }

    var contextReferences: Set<Command.ContextVariable> {
      switch self {
      case .open(let command): Command.ContextVariable.referenced(in: command.path)
      case .text(let insertion): Command.ContextVariable.referenced(in: insertion.input)
      case .runWorkflow(_, let steps): Set(steps.flatMap(\.payload.contextReferences))
      default: []
      }
    }

    var postsInput: Bool {
      switch self {
      case .keyboardSequence, .text, .moveWindowToDesktop: true
      case .runWorkflow(_, let steps): steps.contains { $0.payload.postsInput }
      default: false
      }
    }

    var switchesSpace: Bool {
      switch self {
      case .space, .lastFocusedWindow(acrossSpaces: true): true
      case .runWorkflow(_, let steps): steps.contains { $0.payload.switchesSpace }
      default: false
      }
    }

    var isNavigation: Bool {
      switch self {
      case .focus, .space, .lastFocusedWindow: true
      default: false
      }
    }
  }

  private struct RunState: Sendable {
    struct Target: Sendable {
      let pid: pid_t
      let launchDate: Date

      func matches(_ app: NSRunningApplication?) -> Bool {
        app?.processIdentifier == pid && app?.launchDate == launchDate
      }
    }

    var changed = false
    var keyboardTarget: Target?
    var contextVariables: [String: String] = [:]
    var commandOutput: String?
    var workspaceSession: ServiceWorkspaceSession?
  }

  private enum RunFailure: Error {
    case keyboardTargetChanged, shortcutNameNotUnique, movedWindowNotFocused
    case workspaceApplicationUnavailable, workspaceTargetChanged, workspaceMembershipFull, unsupportedWorkspaceEffect
  }

  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WorkflowRun")
  private let scheduler: WorkflowRuntime.Scheduler<Action, RunState>
  private let runGate = ServiceRunGate()
  private let previousWindowFocus = PreviousWindowFocus()
  private var workspaceSession = ServiceWorkspaceSession()
  private var workspaceObservers: [NSObjectProtocol] = []

  func start() {
    previousWindowFocus.start()
    guard workspaceObservers.isEmpty else { return }

    let center = NSWorkspace.shared.notificationCenter
    workspaceObservers = [
      center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }

        MainActor.assumeIsolated {
          guard let session = self?.workspaceSession, session.allowsAutomaticMembership, !Self.stageManagerEnabled,
                session.history.current?.acceptsLaunchAssignments == true, let id = Self.eligibleWorkspaceAppID(app)
          else { return }

          session.recordLaunch(id)
        }
      },
      center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
        guard let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
        else { return }

        MainActor.assumeIsolated {
          guard let session = self?.workspaceSession, let workspace = session.history.current else { return }

          session.membership.recordFocus(id, in: workspace.id)
        }
      },
      center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
        let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        MainActor.assumeIsolated {
          self?.workspaceSession.prune(NSWorkspace.shared.runningApplications, excluding: pid)
        }
      },
    ]
  }

  func setAutomaticWorkspaceMembership(_ enabled: Bool) {
    workspaceSession.allowsAutomaticMembership = enabled
  }

  func resetWorkspaceSession(from file: ConfigurationFile?) {
    workspaceSession = .init()
    setAutomaticWorkspaceMembership(file?.requiresActivationReview == false)
    guard !Self.stageManagerEnabled, let workspace = file?.defaultDynamicWorkspace else { return }

    let visiblePIDs = Set(ServiceWindowCommands.workspaceWindows().filter {
      $0.id > 0 && $0.alpha == 1 && $0.size.width > 300 && $0.size.height > 200
    }.map(\.pid))
    let host = NSWorkspace.shared
    let visibleIDs = host.runningApplications.filter { visiblePIDs.contains($0.processIdentifier) }
      .compactMap(Self.eligibleWorkspaceAppID)
    workspaceSession.seedDefault(workspace, visibleAppIDs: visibleIDs, frontmostID: host.frontmostApplication?.bundleIdentifier)
  }

  init(openEditor: @escaping @MainActor () async throws -> Void) {
    let windows = ServiceWindowCommands()
    let layouts = HostInput.KeyboardLayoutSession()
    let shortcuts = Shortcuts.Executor()
    let spaces = Spaces.Navigator()
    let accessibility = AccessibilitySystem.Client()
    let previousWindowFocus = previousWindowFocus
    let openDestination: @MainActor (URL, String?) async throws -> Bool = { url, bundleID in
      func open() async throws -> Bool {
        try await HostOpen.openLiteral(url, in: bundleID, openEditor: openEditor)
      }

      if let bundleID, SafariWebAppOpen.applies(to: url, bundleID: bundleID) {
        return try await SafariWebAppOpen.deliver(
          url, bundleID: bundleID, history: previousWindowFocus, accessibility: accessibility, open: open,
        )
      }
      return try await open()
    }
    let shortcutCatalog = Shortcuts.Catalog()
    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
    )
    scheduler = WorkflowRuntime.Scheduler(executor: .init(failurePolicy: { _, _, _ in .abort }) { step, request, context, runChild in
      let frontmost = NSWorkspace.shared.frontmostApplication
      switch request.origin {
      case let .applicationTrigger(bundleID, _) where frontmost?.bundleIdentifier != bundleID:
        return .init(context: context, output: "")
      default: break
      }
      var state = context.snapshot
      if let target = state.keyboardTarget, !target.matches(frontmost) {
        throw RunFailure.keyboardTargetChanged
      }
      let changed: Bool
      var output = ""
      switch step.payload {
      case .runWorkflow(let id, let steps):
        let child = WorkflowRuntime.Request(workflowID: id, origin: request.origin, steps: steps)
        let result = try await runChild(child, .shared(context))
        return .init(context: result.context, output: "")
      case .focus(let kind): changed = try await windows.runFocus(kind, in: frontmost)
      case .appFocus(let command):
        let previous: String? = if case .previous = command.target {
          previousWindowFocus.previousAppBundleIdentifier(relativeTo: frontmost)
        } else {
          nil
        }
        changed = try await windows.runAppFocus(command, current: frontmost, previousBundleID: previous)
        output = command.name
      case .workspace(let workspace):
        changed = try await Self.runWorkspace(workspace, parent: state, origin: request.origin, windows: windows, runChild: runChild)
        output = step.metadata.name
      case .assignWorkspace(let id):
        if let name = try Self.assignWorkspace(id, current: frontmost, session: state.workspaceSession) {
          changed = true
          output = "Assign \(name) to \(step.metadata.name)"
        } else {
          changed = false
        }
      case .moveWorkspace(let workspace):
        changed = try await Self.moveWorkspace(
          workspace, current: frontmost, parent: state, origin: request.origin, windows: windows, runChild: runChild,
        )
      case .workspaceHide(let applications, let protectedIDs, let target):
        changed = try await Self.hideWorkspacePeers(applications, protectedIDs: protectedIDs, target: target)
      case .previousWorkspace:
        if let workspace = state.workspaceSession?.history.previous {
          changed = try await Self.runWorkspace(
            workspace, parent: state, origin: request.origin, windows: windows, runChild: runChild, returning: true,
          )
          output = "Back to \(step.metadata.name)"
        } else {
          changed = false
        }
      case .tiling(let kind): changed = try await windows.runTiling(kind, in: frontmost)
      case .management(let kind): changed = try await windows.runManagement(kind, in: frontmost)
      case .tidy(let command): changed = try await windows.runTidy(command, in: frontmost)
      case .bulk(let kind): changed = try await windows.runBulk(kind)
      case .dismissNotification: changed = try await SystemCommand.dismissNotification()
      case .space(let navigation): changed = try await spaces.move(navigation)
      case .moveWindowToDesktop(let number):
        if let target = try await WindowFocusTarget.focused(in: frontmost, using: accessibility),
           try await spaces.moveWindow(target.id, toDesktop: number) {
          guard try await target.focus(using: accessibility) else { throw RunFailure.movedWindowNotFocused }

          changed = true
        } else {
          changed = false
        }
      case .lastFocusedWindow(let acrossSpaces): changed = try await previousWindowFocus.run(using: spaces, acrossSpaces: acrossSpaces)
      case .keyboardSequence(let sequence):
        changed = try await HostInput.postKeyboardSequence(sequence, to: frontmost, using: poster)
      case .open(let command):
        let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
        let resolved = try ServiceWorkflowValues.resolve(command, variables: variables)
        if try HostOpen.reuseSafariTab(for: command, url: resolved.url) {
          changed = true
        } else {
          changed = try await openDestination(resolved.url, command.application?.bundleIdentifier)
        }
        output = resolved.output
      case .openDestination(let url, let bundleID):
        changed = try await openDestination(url, bundleID)
      case .application(let action, let bundleID, let modifiers):
        if action == .open, modifiers.contains(.switchSpace), !modifiers.contains(.onlyIfNotRunning),
           modifiers.isDisjoint(with: [.background, .hidden]),
           let focused = try await ApplicationSpaceOpen.focusExistingWindow(
             bundleID: bundleID, from: frontmost, using: spaces, history: previousWindowFocus, accessibility: accessibility,
           ) {
          changed = focused
        } else {
          changed = try await HostOpen.runApplication(
            action,
            bundleID: bundleID,
            modifiers: modifiers,
            openEditor: openEditor,
          )
        }
      case .text(let insertion):
        let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
        let resolved = try ServiceWorkflowValues.resolve(insertion, variables: variables)
        changed = try await HostInput.insertText(resolved, to: frontmost, using: poster, layouts: layouts)
      case .shortcut(let command, let captureOutput):
        let id: UUID
        if let uuid = UUID(uuidString: command.shortcutIdentifier) {
          id = uuid
        } else {
          // Legacy files can store names. Resolve exactly one match instead
          // of passing potentially ambiguous names or flags to the CLI.
          let matches = try await shortcutCatalog.refresh().filter { $0.name == command.shortcutIdentifier }
          guard matches.count == 1 else { throw RunFailure.shortcutNameNotUnique }

          id = matches[0].id
        }
        if captureOutput {
          state.commandOutput = try await shortcuts.runCapturingStdout(id.uuidString, cancellation: .checkBeforeLaunch)
        } else {
          let stdout = try await shortcuts.run(id.uuidString, cancellation: .checkBeforeLaunch)
          output = ServiceWorkflowValues.shortcutOutput(name: command.name, stdout: stdout)
        }
        changed = true
      }
      state.changed = state.changed || changed
      return .init(snapshot: state, output: output)
    })
  }

  func run(
    _ id: String,
    in configuration: ConfigurationDocument?,
    reloadFailed: Bool,
    origin: WorkflowRuntime.Origin = .manual,
    workspaceToggle: Bool = false,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard let configuration else { throw .noConfigurationSnapshot }
    guard !reloadFailed else { throw .staleConfiguration }
    guard let file = configuration.file, !file.requiresActivationReview else { throw .activationReviewRequired }

    let matches = file.configurations.flatMap(\.groups).flatMap { group in
      group.workflows.filter { $0.id == id }.map { (group.isEnabled, $0) }
    }
    guard let (groupEnabled, workflow) = matches.first else { throw .workflowNotFound }
    guard matches.count == 1 else { throw .ambiguousWorkflowID }
    guard groupEnabled && workflow.isEnabled else { throw .workflowDisabled }

    let lane: WorkflowRuntime.Lane = workflow.execution == "concurrent" ? .concurrent : .serial
    guard case .steps(let supported) = file.executionSupport(for: workflow) else { throw .unsupportedWorkflow }
    if workspaceToggle {
      guard case .keyboardTrigger = origin, supported.count == 1,
            case .workspace(let workspace, let metadata) = supported[0], !workspace.appToggleModifiers.isEmpty
      else { throw .unsupportedWorkflow }

      return try await execute(
        [.init(metadata: metadata, payload: .moveWorkspace(workspace))], id: id, lane: .serial, origin: origin,
      ).outcome
    }

    return try await execute(Self.makeSteps(supported), id: id, lane: lane, origin: origin).outcome
  }

  private static func makeSteps(_ supported: [ConfigurationDocument.Workflow.ExecutionStep]) -> [WorkflowRuntime.Step<Action>] {
    supported.map { step in
      switch step {
      case .windowFocus(let action, let metadata): return .init(metadata: metadata, payload: .focus(action))
      case .appFocus(let command): return .init(metadata: command.meta, payload: .appFocus(command))
      case .workspace(let workspace, let metadata): return .init(metadata: metadata, payload: .workspace(workspace))
      case .assignWorkspace(let id, let metadata): return .init(metadata: metadata, payload: .assignWorkspace(id))
      case .moveWorkspace(let workspace, let metadata): return .init(metadata: metadata, payload: .moveWorkspace(workspace))
      case .previousWorkspace(let metadata): return .init(metadata: metadata, payload: .previousWorkspace)
      case .windowTiling(let command): return .init(metadata: command.meta, payload: .tiling(command.kind))
      case .windowManagement(let command): return .init(metadata: command.meta, payload: .management(command.kind))
      case .windowTidy(let command): return .init(metadata: command.meta, payload: .tidy(command))
      case .windowSystem(let command): return .init(metadata: command.meta, payload: .bulk(command.kind))
      case .dismissNotification(let metadata): return .init(metadata: metadata, payload: .dismissNotification)
      case .keyboardSequence(let sequence): return .init(metadata: sequence.meta, payload: .keyboardSequence(sequence))
      case .open(let command):
        return .init(metadata: command.meta, payload: .open(command))
      case .application(let command):
        return .init(metadata: command.meta, payload: .application(
          command.action, bundleID: command.application.bundleIdentifier, modifiers: command.modifiers,
        ))
      case .text(let insertion):
        return .init(metadata: insertion.meta, payload: .text(insertion))
      case .shortcut(let command):
        return .init(metadata: command.meta, payload: .shortcut(command))
      case .runWorkflow(let command, let child):
        return .init(metadata: command.meta, payload: .runWorkflow(command.workflowID, steps: makeSteps(child)))
      }
    }
  }

  private static var stageManagerEnabled: Bool {
    UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") == true
  }

  private static func eligibleWorkspaceAppID(_ app: NSRunningApplication) -> String? {
    guard !app.isTerminated, app.activationPolicy == .regular,
          let id = app.bundleIdentifier, app.processIdentifier != getpid(),
          Bundle.main.bundleIdentifier?.caseInsensitiveCompare(id) != .orderedSame,
          NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil,
          NSRunningApplication.runningApplications(withBundleIdentifier: id).filter({ !$0.isTerminated }).count == 1
    else { return nil }

    return id
  }

  private static func workspaceMutationTarget(
    _ current: NSRunningApplication?, session: ServiceWorkspaceSession?,
  ) throws -> (id: String, session: ServiceWorkspaceSession)? {
    guard let session, !stageManagerEnabled else { throw RunFailure.unsupportedWorkspaceEffect }

    let host = NSWorkspace.shared
    guard let current, host.frontmostApplication == current, let id = eligibleWorkspaceAppID(current) else { return nil }

    session.prune(host.runningApplications)
    return (id, session)
  }

  private static func assignWorkspace(
    _ workspaceID: String, current: NSRunningApplication?, session: ServiceWorkspaceSession?,
  ) throws -> String? {
    guard let (id, session) = try workspaceMutationTarget(current, session: session) else { return nil }

    guard session.membership.bundleIdentifiers(for: workspaceID).count < ServiceWorkspaceSession.memberLimit
    else { throw RunFailure.workspaceMembershipFull }

    session.membership.assign(id, to: workspaceID, stageManagerEnabled: false)
    return current?.localizedName ?? id
  }

  private static func moveWorkspace(
    _ workspace: Workspaces.SavedWorkspace, current: NSRunningApplication?, parent: RunState,
    origin: WorkflowRuntime.Origin, windows: ServiceWindowCommands,
    runChild: WorkflowRuntime.Executor<Action, RunState>.RunChild,
  ) async throws -> Bool {
    guard let current, let (id, session) = try workspaceMutationTarget(current, session: parent.workspaceSession)
    else { return false }

    try Task.checkCancellation()
    var proposed = session.membership
    let result = proposed.moveOrRemove(id, to: workspace.id, stageManagerEnabled: false)
    guard proposed.bundleIdentifiers(for: workspace.id).count <= ServiceWorkspaceSession.memberLimit
    else { throw RunFailure.workspaceMembershipFull }

    session.membership = proposed
    if result == .added, session.history.current?.id == workspace.id { return true }

    _ = try await runWorkspace(workspace, parent: parent, origin: origin, windows: windows, runChild: runChild)
    if result == .added, !current.isTerminated, let active = NSWorkspace.shared.frontmostApplication, active != current,
       let activeID = active.bundleIdentifier,
       workspace.applications.contains(where: { $0.bundleIdentifier == activeID })
       || session.membership.bundleIdentifiers(for: workspace.id).contains(activeID) {
      try Task.checkCancellation()
      _ = current.activate(options: [])
    }
    return true
  }

  private static func runWorkspace(
    _ workspace: Workspaces.SavedWorkspace, parent: RunState, origin: WorkflowRuntime.Origin,
    windows: ServiceWindowCommands, runChild: WorkflowRuntime.Executor<Action, RunState>.RunChild,
    returning: Bool = false,
  ) async throws -> Bool {
    guard let session = parent.workspaceSession, !stageManagerEnabled else { throw RunFailure.unsupportedWorkspaceEffect }

    let host = NSWorkspace.shared
    let running = host.runningApplications.filter { !$0.isTerminated }
    session.prune(running)
    let byID = Dictionary(grouping: running) { $0.bundleIdentifier }
    // A workspace with no eligible members must not expand to Clean Workspace.
    let eligible = workspace.applications.filter { !$0.onlyWhenRunning || byID[$0.bundleIdentifier] != nil }
    let staticIDs = Set(workspace.applications.map(\.bundleIdentifier))
    let assigned = session.membership.bundleIdentifiers(for: workspace.id).filter { !staticIDs.contains($0) }
    let dynamicIDs = Set(assigned)
    let bundleIDs = assigned + eligible.map(\.bundleIdentifier)
    guard !bundleIDs.isEmpty else { return false }

    var seen: Set<String> = []
    let catalog: [ApplicationCatalog.Application] = try bundleIDs.filter { seen.insert($0).inserted }.map { bundleID in
      guard Bundle.main.bundleIdentifier?.caseInsensitiveCompare(bundleID) != .orderedSame,
            (byID[bundleID]?.count ?? 0) <= 1, let url = host.urlForApplication(withBundleIdentifier: bundleID)
      else { throw RunFailure.workspaceApplicationUnavailable }

      return .init(bundleIdentifier: bundleID, bundleName: url.deletingPathExtension().lastPathComponent, path: url.path)
    }
    let input = Workspaces.ActivationInput(
      catalog: catalog,
      runningApplications: running.map {
        .init(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier,
              isHidden: $0.isHidden, isFinishedLaunching: $0.isFinishedLaunching)
      },
      windows: ServiceWindowCommands.workspaceWindows(), frontmostBundleIdentifier: host.frontmostApplication?.bundleIdentifier,
      membership: session.membership,
    )
    let protectedIDs = staticIDs.union(dynamicIDs)
    var changed = false
    let childID = UUID().uuidString
    let executor = Workspaces.Executor<RunState>(
      history: session.history,
      captureSnapshot: { RunState() },
      runChild: { step, snapshot in
        let action: Action
        let name: String
        switch step {
        case .application(let app):
          let id = app.application.bundleIdentifier
          if dynamicIDs.contains(id), byID[id]?.first?.isTerminated != false { return }

          name = app.name
          action = .application(app.action, bundleID: id, modifiers: app.modifiers)
        case .hideAllApps(let label, _):
          name = label
          let targetApp = try await Self.workspaceEffectTarget(members: catalog)
          guard let bundleID = targetApp.bundleIdentifier, let launchDate = targetApp.launchDate
          else { throw RunFailure.workspaceTargetChanged }

          let ordered = catalog.filter { $0.bundleIdentifier != bundleID } + catalog.filter { $0.bundleIdentifier == bundleID }
          action = .workspaceHide(
            ordered.map { .init(application: $0) }, protectedIDs: protectedIDs,
            target: .init(pid: targetApp.processIdentifier, launchDate: launchDate),
          )
        case .tiling: throw RunFailure.unsupportedWorkspaceEffect
        }
        let request = WorkflowRuntime.Request<Action>(workflowID: childID, origin: origin, steps: [
          .init(metadata: .init(name: name), payload: action),
        ])
        let result = try await runChild(request, .isolated(snapshot: snapshot), policy: .delayAfterSuccessAndAbortOnFailure)
        changed = changed || result.context.snapshot.changed
      },
      runTiling: { tiling, _ in
        let target = try await Self.workspaceEffectTarget(members: catalog)
        guard try await windows.runWorkspaceTiling(tiling, in: target) else { throw RunFailure.unsupportedWorkspaceEffect }

        changed = true
      },
      resetFocus: { windows.resetFocus() },
      readFocusState: {
        .init(menuBarOwner: host.menuBarOwningApplication?.bundleIdentifier,
              runningBundleIdentifiers: Set(host.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier)))
      },
    )
    if returning {
      _ = try await executor.activatePrevious(input: input, parentSnapshot: parent)
    } else {
      _ = try await executor.activate(workspace, input: input, parentSnapshot: parent)
    }
    return changed
  }

  private static func workspaceEffectTarget(members: [ApplicationCatalog.Application]) async throws -> NSRunningApplication {
    let host = NSWorkspace.shared
    let initial = host.frontmostApplication
    func uniqueApp(_ id: String) -> NSRunningApplication? {
      let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
      return apps.count == 1 ? apps.first : nil
    }
    if let initial, let id = initial.bundleIdentifier, members.contains(where: { $0.bundleIdentifier == id }),
       uniqueApp(id) == initial { return initial }
    guard let target = members.reversed().lazy.compactMap({ uniqueApp($0.bundleIdentifier) }).first
    else { throw RunFailure.workspaceTargetChanged }

    try Task.checkCancellation()
    _ = target.activate(options: .activateAllWindows)
    for _ in 0 ..< 10 {
      let frontmost = host.frontmostApplication
      if frontmost == target, !target.isTerminated { return target }
      guard frontmost == initial, !target.isTerminated else { break }

      try await Task.sleep(for: .milliseconds(20))
    }
    throw RunFailure.workspaceTargetChanged
  }

  private static func hideWorkspacePeers(
    _ applications: [Command.Application], protectedIDs: Set<String>, target: RunState.Target,
  ) async throws -> Bool {
    let host = NSWorkspace.shared
    guard target.matches(host.frontmostApplication) else { throw RunFailure.workspaceTargetChanged }

    let peers = host.runningApplications.filter { app in
      !app.isTerminated && !app.isHidden && !protectedIDs.contains(app.bundleIdentifier ?? "")
    }
    try await SystemCommand.hideAllApps(
      workflowApplications: applications, limitingTo: Set(peers.map(\.processIdentifier)),
      canHide: { target.matches(host.frontmostApplication) },
    )
    guard target.matches(host.frontmostApplication) else { throw RunFailure.workspaceTargetChanged }

    return peers.contains { !$0.isTerminated && $0.isHidden }
  }

  func run(
    _ id: ServiceIPC.CommandID, argument: String?, applicationBundleID: String? = nil, includeOutput: Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    if let applicationBundleID {
      guard id.supportsApplicationBundleID, Command.Open.isBundleIdentifier(applicationBundleID)
      else { throw .invalidRequest }
    }
    if id.requiresArgument {
      guard let argument else { throw .invalidRequest }

      let action: Action
      switch id {
      case .openAppInSpace:
        guard Command.Open.isBundleIdentifier(argument) else { throw .invalidRequest }

        action = .application(.open, bundleID: argument, modifiers: [.switchSpace])
      case .openApp, .closeApp, .hideApp, .unhideApp:
        guard Command.Open.isBundleIdentifier(argument) else { throw .invalidRequest }

        let operation: Command.Application.Action = switch id {
        case .closeApp: .close
        case .hideApp: .hide
        case .unhideApp: .unhide
        default: .open
        }
        action = .application(operation, bundleID: argument)
      case .openURL:
        guard let url = Command.Open.webURL(argument) else { throw .invalidRequest }

        action = .openDestination(url, applicationBundleID: applicationBundleID)
      case .openFile:
        guard let url = Command.Open(path: argument).literalURL, url.isFileURL else { throw .invalidRequest }

        action = .openDestination(url, applicationBundleID: applicationBundleID)
      case .insertText, .pasteText, .typeText:
        let mode: Command.Text.Insertion.Mode = id == .insertText ? .instant : id == .pasteText ? .paste : .typing
        let insertion = Command.Text.Insertion(input: argument, mode: mode)
        guard insertion.isValid, !insertion.input.isEmpty else { throw .invalidRequest }

        action = .text(insertion)
      case .runShortcut:
        guard let uuid = UUID(uuidString: argument) else { throw .invalidRequest }

        action = .shortcut(.init(shortcutIdentifier: uuid.uuidString), captureOutput: includeOutput)
      case .desktopSpace:
        guard let desktop = Int(argument), desktop > 0 else { throw .invalidRequest }

        action = .space(.desktop(desktop))
      case .moveWindowToDesktop:
        guard let desktop = Int(argument), desktop > 0 else { throw .invalidRequest }

        action = .moveWindowToDesktop(desktop)
      default: throw .invalidRequest
      }
      return try await execute(
        [.init(metadata: .init(), payload: action)],
        id: id.rawValue,
        lane: .serial,
        direct: true,
      )
    }
    let action: Action = switch id {
    case .nextWindowInStack: .focus(.moveFocusToNextWindowInStack)
    case .previousWindowInStack: .focus(.moveFocusToPreviousWindowInStack)
    case .nextWindowInSpace: .focus(.moveFocusToNextWindowGlobal)
    case .previousWindowInSpace: .focus(.moveFocusToPreviousWindowGlobal)
    case .lastFocusedWindow: .lastFocusedWindow(acrossSpaces: argument == "--across-spaces")
    case .focusLeft: .focus(.moveFocusToNextWindowOnLeft)
    case .focusRight: .focus(.moveFocusToNextWindowOnRight)
    case .focusUp: .focus(.moveFocusToNextWindowUpwards)
    case .focusDown: .focus(.moveFocusToNextWindowDownwards)
    case .focusTopLeft: .focus(.moveFocusToNextWindowUpperLeftQuarter)
    case .focusTopRight: .focus(.moveFocusToNextWindowUpperRightQuarter)
    case .focusBottomLeft: .focus(.moveFocusToNextWindowLowerLeftQuarter)
    case .focusBottomRight: .focus(.moveFocusToNextWindowLowerRightQuarter)
    case .focusCenter: .focus(.moveFocusToNextWindowCenter)
    case .nextWindowInApp: .focus(.moveFocusToNextWindowFront)
    case .previousWindowInApp: .focus(.moveFocusToPreviousWindowFront)
    case .fillWindow: .tiling(.fill)
    case .centerWindow: .tiling(.center)
    case .tileLeft: .tiling(.left)
    case .tileRight: .tiling(.right)
    case .tileTop: .tiling(.top)
    case .tileBottom: .tiling(.bottom)
    case .tileTopLeft: .tiling(.topLeft)
    case .tileTopRight: .tiling(.topRight)
    case .tileBottomLeft: .tiling(.bottomLeft)
    case .tileBottomRight: .tiling(.bottomRight)
    case .zoomWindow: .tiling(.zoom)
    case .previousWindowSize: .tiling(.previousSize)
    case .arrangeLeftRight: .tiling(.arrangeLeftRight)
    case .arrangeRightLeft: .tiling(.arrangeRightLeft)
    case .arrangeTopBottom: .tiling(.arrangeTopBottom)
    case .arrangeBottomTop: .tiling(.arrangeBottomTop)
    case .arrangeLeftQuarters: .tiling(.arrangeLeftQuarters)
    case .arrangeRightQuarters: .tiling(.arrangeRightQuarters)
    case .arrangeTopQuarters: .tiling(.arrangeTopQuarters)
    case .arrangeBottomQuarters: .tiling(.arrangeBottomQuarters)
    case .arrangeDynamicQuarters: .tiling(.arrangeDynamicQuarters)
    case .arrangeQuarters: .tiling(.arrangeQuarters)
    case .moveToNextDisplay: .management(.moveToNextDisplay(mode: .center))
    case .moveToNextDisplayRelative: .management(.moveToNextDisplay(mode: .relative))
    case .tidyWindows: .tidy(.init())
    case .fillAllWindows: .bulk(.fillAllOpenWindows)
    case .minimizeAllWindows: .bulk(.minimizeAllOpenWindows)
    case .dismissNotification: .dismissNotification
    case .nextSpace: .space(.adjacent(.next, wrap: argument == "--wrap"))
    case .previousSpace: .space(.adjacent(.previous, wrap: argument == "--wrap"))
    case .backSpace: .space(.back)
    case .openApp, .openAppInSpace, .openURL, .openFile, .insertText, .pasteText, .typeText, .runShortcut,
         .closeApp, .hideApp, .unhideApp, .setKeyboardMode, .clearKeyboardMode, .desktopSpace,
         .moveWindowToDesktop: throw .invalidRequest
    }
    return try await execute(
      [.init(metadata: .init(), payload: action)],
      id: id.rawValue,
      lane: .serial,
      direct: true,
    )
  }

  private func execute(
    _ steps: [WorkflowRuntime.Step<Action>],
    id: String,
    lane: WorkflowRuntime.Lane,
    origin: WorkflowRuntime.Origin = .manual,
    direct: Bool = false,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    // An in-flight run can finish against its old snapshot, but its Workspace
    // steps must not repopulate history after a configuration reload.
    let runWorkspaceSession = direct ? nil : workspaceSession
    let postsInput = steps.contains(where: { $0.payload.postsInput })
    let submittedTarget = if direct && postsInput, let app = NSWorkspace.shared.frontmostApplication,
                             let launchDate = app.launchDate {
      RunState.Target(pid: app.processIdentifier, launchDate: launchDate)
    } else {
      nil as RunState.Target?
    }
    let policy: ServiceRunGate.Policy = if !direct {
      .rejectIfBusy
    } else if steps.first?.payload.isNavigation == true {
      .latestNavigation
    } else {
      .enqueue
    }
    guard try await runGate.acquire(policy) else { return .init(.noOp) }

    defer { runGate.release() }
    guard !Task.isCancelled, !runGate.isStopped else { throw .unavailable }
    guard !steps.isEmpty else { return .init(.noOp) }

    if steps.contains(where: { $0.payload.needsAccessibility }) {
      guard AXIsProcessTrusted() else { throw .accessibilityRequired }
    }
    if steps.contains(where: { $0.payload.switchesSpace }) {
      guard CGPreflightPostEventAccess() else { throw .accessibilityRequired }
    }

    var state = RunState(workspaceSession: runWorkspaceSession)
    if case .keyboardTrigger(let pid) = origin {
      guard let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier == pid, let launchDate = app.launchDate else { return .init(.noOp) }

      state.keyboardTarget = .init(pid: pid, launchDate: launchDate)
    }
    if postsInput {
      guard CGPreflightPostEventAccess() else { throw .accessibilityRequired }
      guard let app = NSWorkspace.shared.frontmostApplication,
            let launchDate = app.launchDate, app.processIdentifier != getpid(),
            !direct || submittedTarget?.matches(app) == true else { return .init(.noOp) }

      state.keyboardTarget = .init(pid: app.processIdentifier, launchDate: launchDate)
    }

    let request = WorkflowRuntime.Request(
      workflowID: id, origin: origin, steps: steps,
    )
    do {
      let references = Set(steps.flatMap(\.payload.contextReferences))
      if !references.isEmpty {
        guard let app = NSWorkspace.shared.frontmostApplication,
              state.keyboardTarget?.matches(app) ?? true else { return .init(.noOp) }

        state.contextVariables = try await ServiceWorkflowContext.capture(references, in: app)
      }
      let run = scheduler.start(request, from: .init(snapshot: state), lane: lane)
      let result: WorkflowRuntime.Result<RunState> = if case .keyboardTrigger = origin {
        // Replacing the binding cancels its caller, not the scheduler's task.
        try await withTaskCancellationHandler {
          try await run.value
        } onCancel: {
          run.cancel()
        }
      } else {
        try await run.value
      }
      let snapshot = result.context.snapshot
      return .init(snapshot.changed ? .succeeded : .noOp, output: snapshot.commandOutput)
    } catch {
      if let failure = error as? AccessibilitySystem.Failure {
        log.error("Accessibility \(String(describing: failure.kind), privacy: .public) in \(failure.operation, privacy: .public); status \(failure.rawAXStatus ?? 0, privacy: .public)")
      } else {
        log.error("Execution failed (\(String(reflecting: type(of: error)), privacy: .public)): \(String(describing: error), privacy: .private)")
      }
      throw direct ? .commandFailed : .workflowFailed
    }
  }

  func stop() {
    for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    workspaceObservers.removeAll()
    previousWindowFocus.stop()
    runGate.stop()
    scheduler.cancelAll()
  }
}
