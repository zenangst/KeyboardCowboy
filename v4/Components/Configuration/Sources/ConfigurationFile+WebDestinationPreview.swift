import Commands
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationDocument.Workflow {
  public var missingWebHandler: String? {
    guard isEnabled, let command = archivedLiteralOpen, command.literalURL?.scheme == "https",
          let app = command.application, Self.isSavedWebApp(app.bundleIdentifier),
          app.path.hasPrefix("/"), !FileManager.default.fileExists(atPath: app.path) else { return nil }

    return app.bundleIdentifier
  }

  fileprivate func previewPath(_ compiler: KeyboardTriggers.Compiler) -> [KeyboardTriggers.Signature]? {
    struct Trigger: Decodable {
      struct Keyboard: Decodable { let shortcuts: [KeyboardTriggers.SavedShortcut] }
      let keyboardShortcuts: Keyboard
    }
    guard let trigger else { return [] }

    let data = Data(trigger.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    guard fields["keyboardShortcuts"] != nil else { return [] }
    guard let decoded = try? JSONDecoder().decode(Trigger.self, from: data) else { return nil }

    return compiler.signatures(for: decoded.keyboardShortcuts.shortcuts)
  }
}

extension ConfigurationFile {
  private struct WebPeerClaims {
    var exact: String?
    var shared: String?
    var incoming: String?
    var sameURL: String?
    var unresolved: Bool
  }

  private struct WebPeerContext {
    let id: String
    let wrapper: URL
    let command: Command.Open
    let path: [KeyboardTriggers.Signature]
    let root: KeyboardTriggers.Signature
    let compiler: KeyboardTriggers.Compiler
  }

  private struct WebClaimsSummary {
    var exact = [String]()
    var shared = [String]()
    var incoming = [String]()
    var sameURL = [String]()
    var unresolved = 0
  }

  public struct WebDestinationPreview: Sendable {
    public let savedHandler: String
    public let destination: String
    public let candidate: String
    public let matchesManifest: Bool
    public let exactClaims: [String]
    public let sameURLClaims: [String]
    public let prefixClaims: [String]
    public let incomingClaims: [String]
    public let unresolved: Int
    public fileprivate(set) var jointReview: JointReview?

    public struct JointReview: Sendable {
      public let atRisk: Int
      public let preservesRoutes: Bool
    }
  }

  /// Preview never returns a savable configuration.
  public func previewWebDestination(
    at address: ConfigurationWriter.WorkflowAddress,
    wrapper: URL,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) throws -> WebDestinationPreview {
    try webCopyReview(at: address, wrapper: wrapper, layout: layout, registrations: registrations).preview
  }

  /// Recheck the selected wrapper and all owners on confirmation. Keep the original workflow intact.
  public func stagingWebShortcutCopy(
    at address: ConfigurationWriter.WorkflowAddress,
    wrapper: URL,
    expectedHandler: String,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) throws -> Self {
    let review = try webCopyReview(at: address, wrapper: wrapper, layout: layout, registrations: registrations)
    guard review.preview.candidate == expectedHandler,
          let staged = review.staged else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    return staged
  }

  private func webCopyReview(
    at address: ConfigurationWriter.WorkflowAddress,
    wrapper: URL,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) throws -> (preview: WebDestinationPreview, staged: Self?) {
    var result = try webClaims(at: address, wrapper: wrapper, layout: layout, registrations: registrations)
    guard result.matchesManifest, result.exactClaims.isEmpty, result.unresolved == 0,
          var probe = try replacementCopy(at: address, wrapper: wrapper, id: result.candidate),
          let copyID = probe.configurations[0].groups.last?.workflows.first?.id else { return (result, nil) }

    var baseline = self
    baseline.requiresActivationReview = false
    probe.requiresActivationReview = false
    var expected = baseline.approvedImportedKeyboardRoutes(layout: layout)
    let pending = probe.approvedImportedKeyboardRoutes(layout: layout)
    let atRisk = expected.filter { pending[$0.key] != $0.value }.count
    let proposals = probe.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let preserves = probe.stageJointRoute(copyID, id: result.candidate, proposals: proposals, expected: &expected) &&
      probe.approvedImportedKeyboardRoutes(layout: layout) == expected &&
      probe.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) == baseline
      .legacyKeyboardRoutes(
        layout: layout,
        requireMarker: false,
        shellOnly: true,
      )
    result.jointReview = .init(atRisk: atRisk, preservesRoutes: preserves)
    probe.requiresActivationReview = true
    return (result, preserves ? probe : nil)
  }

  /// Release the large workflow and route temporaries before entering the compiler on a worker stack.
  @inline(never) private func webClaims(
    at address: ConfigurationWriter.WorkflowAddress,
    wrapper: URL,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) throws -> WebDestinationPreview {
    let workflow = try workflow(at: address)
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard let config = configurations.first(where: { $0.id == address.configurationID }),
          let group = config.groups.first(where: { $0.id == address.groupID }), group.isEnabled,
          let saved = workflow.missingWebHandler, let command = workflow.archivedLiteralOpen,
          group.originalKeyboardScope.supported, group.originalKeyboardScope.claims == [saved],
          let path = workflow.previewPath(compiler),
          let root = path.first else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }
    guard wrapper.isFileURL, let id = Bundle(url: wrapper)?.bundleIdentifier, id != saved,
          GuardedApplicationLaunch.requiresWebAppIdentity(id)
    else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let apps = registrations(id)
    guard let app = apps.first, GuardedApplicationLaunch(identifier: id, savedURL: wrapper, registrations: {
      $0 == id ? apps : registrations($0)
    }) != nil else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let claims = peerClaims(
      in: config,
      excluding: workflow.id,
      context: WebPeerContext(
        id: id,
        wrapper: wrapper,
        command: command,
        path: path,
        root: root,
        compiler: compiler,
      ),
    )
    return .init(
      savedHandler: saved,
      destination: command.path,
      candidate: id,
      matchesManifest: app.coversHTTPS(command.path),
      exactClaims: claims.exact,
      sameURLClaims: claims.sameURL,
      prefixClaims: claims.shared,
      incomingClaims: claims.incoming,
      unresolved: claims.unresolved,
    )
  }

  private func peerClaims(
    in config: ConfigurationDocument.Configuration,
    excluding workflowID: String,
    context: WebPeerContext,
  ) -> WebClaimsSummary {
    var result = WebClaimsSummary()
    for peerGroup in config.groups where peerGroup.isEnabled {
      let scope = peerGroup.originalKeyboardScope
      let applies = scope.claims.contains(context.id) ||
        (scope.claims.contains(nil) && scope.excluded?.contains(context.id) != true)
      for peer in peerGroup.workflows where peer.isEnabled && peer.id != workflowID {
        let claims = peerClaims(peer, groupName: peerGroup.name, applies: applies, context: context)
        if let claim = claims.exact { result.exact.append(claim) }
        if let claim = claims.shared { result.shared.append(claim) }
        if let claim = claims.incoming { result.incoming.append(claim) }
        if let claim = claims.sameURL { result.sameURL.append(claim) }
        if claims.unresolved { result.unresolved += 1 }
      }
    }
    return result
  }

  private func peerClaims(
    _ peer: ConfigurationDocument.Workflow,
    groupName: String,
    applies: Bool,
    context: WebPeerContext,
  ) -> WebPeerClaims {
    let name = "\(groupName) › \(peer.name)"
    var paths = [[KeyboardTriggers.Signature]]()
    var unresolved = false
    if applies {
      if let keys = peer.previewPath(context.compiler) {
        paths.append(keys)
      } else {
        unresolved = true
      }
    }
    if let marker = peer.importedKeyboardRoute, marker.matchesScope(context.id) {
      paths.append(marker.keys.map(\.signature))
    }
    let applicableKeys = [peer.keyboardActivation, peer.keyboardModeActivation]
      .compactMap(\.self)
      .filter { $0.bundleIdentifier == nil || $0.bundleIdentifier == context.id }
    for key in applicableKeys {
      paths.append([.init(keyCode: key.keyCode, workflowModifiers: key.modifiers)])
    }
    let sequence = peer.keyboardSequenceActivation
    if sequence?.bundleIdentifier == nil || sequence?.bundleIdentifier == context.id, let sequence {
      paths.append(sequence.chords.map { .init(keyCode: $0.keyCode, workflowModifiers: $0.modifiers) })
    }
    // Leader matching ignores side and transport bits. A longer path also needs this prefix.
    let exact = paths.contains { $0.map(\.workflowSignature).starts(with: context.path.map(\.workflowSignature)) }
    let sameURL = exact && peer.archivedLiteralOpen.map {
      $0.application?.bundleIdentifier == context.id && $0.application?.path == context.wrapper.path &&
        $0.path.utf8.elementsEqual(context.command.path.utf8)
    } == true
    return WebPeerClaims(
      exact: exact ? name : nil,
      shared: !exact && paths.contains { $0.first?.workflowSignature == context.root.workflowSignature } ? name : nil,
      incoming: paths.contains { $0.dropFirst().contains(context.root) } ? name : nil,
      sameURL: sameURL ? name : nil,
      unresolved: unresolved,
    )
  }

  @inline(never) private func replacementCopy(
    at address: ConfigurationWriter.WorkflowAddress,
    wrapper: URL,
    id: String,
  ) throws -> Self? {
    guard configurations.count == 1, workflowIDCounts[address.workflowID] == 1,
          let g = configurations[0].groups.firstIndex(where: { $0.id == address.groupID }),
          let w = configurations[0].groups[g].workflows.firstIndex(where: { $0.id == address.workflowID })
    else { return nil }

    let group = configurations[0].groups[g]
    let source = group.workflows[w]
    guard !source.hasExplicitActivation, source.reviewedQuoteLayerTap == nil, source.reviewedLayoutConversion == nil,
          source.commands.count == 1,
          let row = source.commands.first, let command = source.archivedLiteralOpen else { return nil }

    let application = Command.Open(
      application: .init(
        bundleIdentifier: id,
        bundleName: wrapper.deletingPathExtension().lastPathComponent,
        path: wrapper.path,
      ),
      path: command.path,
      meta: command.meta.copy(),
    )
    let payload = try JSONEncoder().encode(["openCommand": application])
    guard let payloadJSON = String(data: payload, encoding: .utf8) else { return nil }

    let copy = ConfigurationDocument.CommandRow(
      id: application.meta.id,
      name: row.name,
      isEnabled: row.isEnabled,
      kind: row.kind,
      content: .open(application),
      legacyPayload: .init(payloadJSON),
    )
    let leaf = ConfigurationDocument.Workflow(
      id: UUID().uuidString,
      name: source.name,
      isEnabled: true,
      commands: [copy],
      execution: source.execution,
      trigger: source.trigger,
    )
    guard leaf.originalOpenDestination == application else { return nil }

    // A scope belongs to a group. Append a new one without moving the source or changing its siblings.
    let rule = try JSONEncoder().encode(["allowedBundleIdentifiers": [id]])
    guard let ruleJSON = String(data: rule, encoding: .utf8) else { return nil }

    var probe = self
    probe.configurations[0].groups.append(.init(
      id: UUID().uuidString,
      name: "\(group.name) — \(wrapper.lastPathComponent)",
      symbol: group.symbol,
      color: group.color,
      isEnabled: true,
      workflows: [leaf],
      rule: .init(ruleJSON),
    ))
    return probe
  }

  @inline(never) private mutating func stageJointRoute(
    _ workflowID: String,
    id: String,
    proposals: [String: ImportedKeyboardRoute],
    expected: inout [String: ImportedKeyboardRoute],
  ) -> Bool {
    guard let route = proposals[workflowID], route.leaderKey == true, route.keys.count == 2,
          expected.values
            .contains(where: { $0.leaderKey == true && $0.allowedBundles.contains(id) && $0.matchesScope(id) &&
                $0.keys.first?.signature == route.keys[0].signature && $0.requiredSharedPrecedingKey == route
                .requiredSharedPrecedingKey
            }),
          route.allowedBundles == [id], expected.updateValue(route, forKey: workflowID) == nil,
          let g = configurations[0].groups.firstIndex(where: { $0.workflows.first?.id == workflowID })
    else { return false }

    configurations[0].groups[g].workflows[0].importedKeyboardRoute = route
    return true
  }
}

extension GuardedApplicationLaunch.Registration {
  /// Conservative same-origin subset. No redirects, www aliases or assumed scope expansion.
  func coversHTTPS(_ literal: String) -> Bool {
    func components(_ text: String) -> URLComponents? {
      guard let url = URLComponents(string: text, encodingInvalidCharacters: false),
            url.scheme == "https", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, url.percentEncodedHost?.contains("%") == false,
            !url.percentEncodedPath.contains("%"),
            !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }

      return url
    }
    guard let manifest = info["Manifest"] as? [String: Any], let start = manifest["start_url"] as? String,
          let base = components(start), let host = base.host, let target = components(literal),
          target.host == host else { return false }

    let scope: String
    if let raw = manifest["scope"] {
      guard let value = raw as? String, !value.hasPrefix("//"),
            let parsed = components(value.hasPrefix("/") ? "https://\(host)\(value)" : value),
            parsed.host == base.host, parsed.query == nil, parsed.fragment == nil else { return false }

      scope = parsed.path
    } else {
      scope = base.path.lastIndex(of: "/").map { String(base.path[...$0]) } ?? "/"
    }
    return scope.hasSuffix("/") && (base.path.isEmpty ? "/" : base.path)
      .hasPrefix(scope) && (target.path.isEmpty ? "/" : target.path).hasPrefix(scope)
  }
}
