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
  public struct WebDestinationPreview: Sendable {
    public let savedHandler: String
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

  /// Only return diagnostics. Neither the provisional nor the joint copy can be saved.
  public func previewWebDestination(at address: ConfigurationWriter.WorkflowAddress, wrapper: URL,
                                    layout: KeyCodeSystem.Layout.ShortcutLookup,
                                    registrations: (String) -> [GuardedApplicationLaunch.Registration]) throws -> WebDestinationPreview
  {
    var result = try webClaims(at: address, wrapper: wrapper, layout: layout, registrations: registrations)
    guard result.matchesManifest, result.exactClaims.isEmpty, result.unresolved == 0,
          var probe = try replacementCopy(at: address, wrapper: wrapper, id: result.candidate) else { return result }

    var baseline = self
    baseline.requiresActivationReview = false
    probe.requiresActivationReview = false
    var expected = baseline.approvedImportedKeyboardRoutes(layout: layout)
    let pending = probe.approvedImportedKeyboardRoutes(layout: layout)
    let atRisk = expected.filter { pending[$0.key] != $0.value }.count
    let proposals = probe.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let preserves = probe.stageJointRoute(address.workflowID, id: result.candidate, proposals: proposals, expected: &expected) &&
      probe.approvedImportedKeyboardRoutes(layout: layout) == expected &&
      probe.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) == baseline.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    result.jointReview = .init(atRisk: atRisk, preservesRoutes: preserves)
    return result
  }

  /// Release the large workflow and route temporaries before entering the compiler on a worker stack.
  @inline(never) private func webClaims(at address: ConfigurationWriter.WorkflowAddress, wrapper: URL,
                                        layout: KeyCodeSystem.Layout.ShortcutLookup,
                                        registrations: (String) -> [GuardedApplicationLaunch.Registration]) throws -> WebDestinationPreview
  {
    let workflow = try workflow(at: address)
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard let config = configurations.first(where: { $0.id == address.configurationID }),
          let group = config.groups.first(where: { $0.id == address.groupID }), group.isEnabled,
          let saved = workflow.missingWebHandler, let command = workflow.archivedLiteralOpen,
          group.originalKeyboardScope.supported, group.originalKeyboardScope.claims == [saved],
          let path = workflow.previewPath(compiler), let root = path.first else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }
    guard wrapper.isFileURL, let id = Bundle(url: wrapper)?.bundleIdentifier, id != saved,
          GuardedApplicationLaunch.requiresWebAppIdentity(id) else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let apps = registrations(id)
    guard let app = apps.first, GuardedApplicationLaunch(identifier: id, savedURL: wrapper, registrations: {
      $0 == id ? apps : registrations($0)
    }) != nil else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    var exact = [String](), shared = [String](), incoming = [String](), sameURL = [String]()
    var unresolved = 0
    for peerGroup in config.groups where peerGroup.isEnabled {
      let scope = peerGroup.originalKeyboardScope
      let applies = scope.claims.contains(id) || (scope.claims.contains(nil) && scope.excluded?.contains(id) != true)
      for peer in peerGroup.workflows where peer.isEnabled && peer.id != workflow.id {
        let name = "\(peerGroup.name) › \(peer.name)"
        let marker = peer.importedKeyboardRoute
        var paths = [[KeyboardTriggers.Signature]]()
        if applies {
          if let keys = peer.previewPath(compiler) { paths.append(keys) }
          else { unresolved += 1 }
        }
        if let marker, marker.matchesScope(id) { paths.append(marker.keys.map(\.signature)) }
        for key in [peer.keyboardActivation, peer.keyboardModeActivation].compactMap(\.self) where key.bundleIdentifier == nil || key.bundleIdentifier == id {
          paths.append([.init(keyCode: key.keyCode, workflowModifiers: key.modifiers)])
        }
        if let sequence = peer.keyboardSequenceActivation, sequence.bundleIdentifier == nil || sequence.bundleIdentifier == id {
          paths.append(sequence.chords.map { .init(keyCode: $0.keyCode, workflowModifiers: $0.modifiers) })
        }
        if paths.contains(path) {
          exact.append(name)
          if let other = peer.archivedLiteralOpen, other.application?.bundleIdentifier == id,
             other.application?.path == wrapper.path, other.path.utf8.elementsEqual(command.path.utf8) { sameURL.append(name) }
        } else if paths.contains(where: { $0.first?.workflowSignature == root.workflowSignature }) {
          shared.append(name)
        }
        if paths.contains(where: { $0.dropFirst().contains(root) }) { incoming.append(name) }
      }
    }
    return .init(savedHandler: saved, candidate: id, matchesManifest: app.coversHTTPS(command.path),
                 exactClaims: exact, sameURLClaims: sameURL, prefixClaims: shared, incomingClaims: incoming, unresolved: unresolved)
  }

  @inline(never) private func replacementCopy(at address: ConfigurationWriter.WorkflowAddress, wrapper: URL, id: String) throws -> Self? {
    guard configurations.count == 1, workflowIDCounts[address.workflowID] == 1,
          let g = configurations[0].groups.firstIndex(where: { $0.id == address.groupID }),
          let w = configurations[0].groups[g].workflows.firstIndex(where: { $0.id == address.workflowID }) else { return nil }

    let group = configurations[0].groups[g]
    var leaf = group.workflows[w]
    guard !leaf.hasExplicitActivation, leaf.reviewedLayoutConversion == nil, leaf.commands.count == 1,
          let row = leaf.commands.first, let command = leaf.archivedLiteralOpen else { return nil }

    let application = Command.Open(application: .init(bundleIdentifier: id, bundleName: wrapper.deletingPathExtension().lastPathComponent, path: wrapper.path),
                                   path: command.path, meta: command.meta)
    let payload = try JSONEncoder().encode(["openCommand": application])
    leaf.commands[0] = .init(id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
                             content: .open(application), legacyPayload: .init(String(decoding: payload, as: UTF8.self)))
    guard leaf.originalOpenDestination == application else { return nil }

    // A scope belongs to a group. Model only the selected workflow, never its siblings.
    let rule = try JSONEncoder().encode(["allowedBundleIdentifiers": [id]])
    var probe = self
    probe.configurations[0].groups[g].workflows.remove(at: w)
    probe.configurations[0].groups.insert(.init(id: UUID().uuidString, name: group.name, symbol: group.symbol, color: group.color,
                                                isEnabled: true, workflows: [leaf], rule: .init(String(decoding: rule, as: UTF8.self))), at: g + 1)
    return probe
  }

  @inline(never) private mutating func stageJointRoute(_ workflowID: String, id: String, proposals: [String: ImportedKeyboardRoute],
                                                       expected: inout [String: ImportedKeyboardRoute]) -> Bool
  {
    guard let route = proposals[workflowID],
          route.allowedBundles == [id], expected.updateValue(route, forKey: workflowID) == nil,
          let g = configurations[0].groups.firstIndex(where: { $0.workflows.first?.id == workflowID }) else { return false }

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
            !url.percentEncodedPath.contains("%"), !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }

      return url
    }
    guard let manifest = info["Manifest"] as? [String: Any], let start = manifest["start_url"] as? String,
          let base = components(start), let host = base.host, let target = components(literal), target.host == host else { return false }

    let scope: String
    if let raw = manifest["scope"] {
      guard let value = raw as? String, !value.hasPrefix("//"),
            let parsed = components(value.hasPrefix("/") ? "https://\(host)\(value)" : value),
            parsed.host == base.host, parsed.query == nil, parsed.fragment == nil else { return false }

      scope = parsed.path
    } else {
      scope = base.path.lastIndex(of: "/").map { String(base.path[...$0]) } ?? "/"
    }
    return scope.hasSuffix("/") && (base.path.isEmpty ? "/" : base.path).hasPrefix(scope) && (target.path.isEmpty ? "/" : target.path).hasPrefix(scope)
  }
}
