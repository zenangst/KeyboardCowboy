import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

extension ConfigurationFile.LegacyKeyboardCompiler {
  /// Keep archive decoding and ownership resolution in separate worker-stack frames.
  @inline(never) func collectClaims() -> Bool {
    for group in configuration.groups where group.isEnabled {
      let scope = group.originalKeyboardScope
      for workflow in group.keyboardClaimRows where workflow.isEnabled {
        collectExplicitRoots(workflow)
        let keyboardOnly: Bool
        let options: KeyboardTriggers.ClaimOptions?
        let shortcuts: [KeyboardTriggers.SavedShortcut]
        let knownChords: Bool
        let omitsModifiers: Bool
        if let binding = workflow.keyboardBinding {
          keyboardOnly = true
          options = .init(binding)
          shortcuts = binding.savedShortcuts
          knownChords = true
          omitsModifiers = binding.shortcuts.allSatisfy { $0.modifiers == nil }
        } else {
          guard let trigger = workflow.trigger else { continue }

          let data = Data(trigger.source.utf8)
          do {
            guard let claim = try V3KeyboardBinding.claim(data) else { continue }
            guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data) else { return false }

            keyboardOnly = claim.keyboardOnly
            options = claim.options
            shortcuts = claim.shortcuts
            knownChords = claim.knownChords
            omitsModifiers = claim.omitsModifiers
          } catch {
            return false
          }
        }

        // v3 skips unresolved keys while building the cache. Reserve the first resolved root,
        // even when the incomplete route itself cannot migrate.
        let signatures = shortcuts.compactMap(compiler.signature)
        guard let root = signatures.first else { continue }

        let sameModifiers = signatures.allSatisfy { $0.workflowSignature.flags == root.workflowSignature.flags }
        let source = TriggerPath(
          group: group, workflow: workflow, scope: scope, keyboardOnly: keyboardOnly, options: options,
          knownChords: knownChords, omitsModifiers: omitsModifiers, shortcuts: shortcuts,
          signatures: signatures, root: root, sameModifiers: sameModifiers,
        )
        guard let continuations = collectContinuations(source) else { return false }

        collectModeBindings(source)
        let candidate = ClaimCandidate(owner: self, source: source, incomingPath: continuations.incoming)
        if group.shortcutReservations?.contains(where: { $0.id == workflow.id }) == true {
          candidate.recordClaims()
          continue
        }
        candidate.collect()
      }
    }
    return true
  }

  /// Explicit native activations reserve roots independently of retained legacy claims.
  private func collectExplicitRoots(_ workflow: ConfigurationDocument.Workflow) {
    if let code = workflow.reviewedOriginalKeyCode { reviewedCodes.insert(code) }
    for chord in [workflow.keyboardActivation, workflow.keyboardModeActivation].compactMap(\.self) {
      reservedRoots.append(.init(
        code: chord.keyCode,
        modifiers: chord.modifiers,
        bundle: chord.bundleIdentifier,
        acceptsFnAlias: !(workflow.keyboardActivation?.consumesInput == true && workflow.keyboardPeek != nil),
      ))
    }
    if let sequence = workflow.keyboardSequenceActivation, let first = sequence.chords.first {
      reservedRoots.append(.init(
        code: first.keyCode,
        modifiers: first.modifiers,
        bundle: sequence.bundleIdentifier,
        acceptsFnAlias: false,
      ))
    }
  }

  /// A path's derived values are shared by classification and recording, never by different workflows.
  final class ClaimCandidate {
    typealias ImportedKeyboardRoute = ConfigurationFile.ImportedKeyboardRoute
    let owner: ConfigurationFile.LegacyKeyboardCompiler
    let source: TriggerPath
    let incomingPath: [ImportedKeyboardRoute.Key]?
    var route: ImportedKeyboardRoute?
    init(
      owner: ConfigurationFile.LegacyKeyboardCompiler,
      source: TriggerPath,
      incomingPath: [ImportedKeyboardRoute.Key]?,
    ) {
      self.owner = owner
      self.source = source
      self.incomingPath = incomingPath
    }

    lazy var savedFocus: Command.WindowFocus? = workflow.importedOriginalWindowFocus
    lazy var ordinaryChord: Bool = scope.supported && shortcuts.count == 1 &&
      options?.present.isSubset(of: [.allowRepeat]) == true
    lazy var ordinaryScopedChord: Bool = ordinaryChord && scope.bundle != nil
    lazy var hide: Command.Application? = hideCommand()
    lazy var relocation: ConfigurationFile
      .RelocatedOpen? = ordinaryScopedChord && options?.allowRepeat == false && !shortcuts[0].modifiers
      .isEmpty
      ? workflow.validRelocation : nil
    lazy var canResize: Bool = ordinaryChord && scope.claims.count == 1 && !shortcuts[0].modifiers.isEmpty
    lazy var chain: [Command.WindowManagement]? = canResize ? workflow.originalResizeChain : nil
    lazy var resize: Command.WindowManagement? = canResize ? chain?.first ?? workflow.originalEdgeResize : nil
    lazy var scopedMenuSequence: Bool = scope.supported && scope.bundle != nil && scope.claims.count == 1 && (2 ... 3)
      .contains(shortcuts.count) &&
      options?.present.isSubset(of: [.allowRepeat]) == true
    lazy var buttonSequence: Bool = scopedMenuSequence && signatures.count == 2 && shortcuts.count == 2 &&
      root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue &&
      (signatures[1] == root || signatures[1].workflowSignature.flags == 0)
    lazy var canPress: Bool = scope.claims.count == 1 && !shortcuts[0].modifiers
      .isEmpty && options?.allowRepeat != true
    lazy var buttonPair: (Command.UIElement, Command.UIElement)? = ordinaryScopedChord && canPress ? workflow
      .serialButtonPair : nil
    lazy var button: Command.UIElement? = (ordinaryScopedChord || buttonSequence) && canPress ? buttonPair?
      .0 ?? workflow
      .originalButton : nil
    lazy var predicate: Command.UIElement.ButtonPredicate? = ordinaryScopedChord && canPress ? workflow
      .keyboardButtonPredicate : nil
    lazy var globalKeyPair: Bool = ordinaryChord && !group.hasApplicationScope &&
      options?.allowRepeat == false &&
      workflow.commands.first(where: \.isEffectivelyEnabled)?.isKeyboardClaim == true
    /// v3 dispatches exact keyboard/menu-only runs before checking the hold scheduler.
    lazy var timedSerial: Bool = workflow.execution == "serial" && scope.supported && scope.bundle != nil && shortcuts
      .count == 1 &&
      options?.present.isSubset(of: [.allowRepeat, .holdDuration]) == true &&
      workflow.legacyLeaderDelay != nil && workflow.commands.filter(\.isEffectivelyEnabled).allSatisfy {
        $0.isKeyboardClaim || $0.kind == "menuBarCommand"
      }

    lazy var pair: Data? = (ordinaryScopedChord || scopedMenuSequence || globalKeyPair || timedSerial) && scope.claims
      .count == 1 && !shortcuts[0].modifiers.isEmpty
      ? workflow.originalKeyboardPairDigest(
        layout: owner.layout,
        allowTriple: scope.bundle != nil,
        allowMenuHandoff: ordinaryScopedChord,
        nonRepeatingBundle: ordinaryScopedChord && options?.allowRepeat == false ? scope.bundle : nil,
      ) : nil
    lazy var sharedPair: Bool = pair != nil && scopedMenuSequence
    lazy var controlDelay: Int? = resolveControlDelay()
    lazy var radioLeaf: Bool = (controlDelay ?? 0) > 0 && signatures
      .count == 2 && options?.keepLastPartialMatch == true
    lazy var keypadText: Bool = isKeypadText()
    lazy var text: Data? = keypadText ||
      (scope.supported && scope.claims.count == 1 && (1 ... 2).contains(shortcuts.count) &&
        !shortcuts[0].modifiers.isEmpty && options?.present.isSubset(of: [.allowRepeat]) == true)
      ? workflow.originalTextDigest : nil
    lazy var replacement: ImportedKeyboardRoute.Key? = signatures.count == 1 ? replacementKey() : nil
    lazy var keyTap: ImportedKeyboardRoute.Key? = signatures.count == 1 && options?.allowRepeat == false
      ? workflow.originalKeyTap(layout: owner.layout) : nil
    lazy var spaceOpen: Command.Application? = !group.hasApplicationScope && signatures
      .count == 1 && options?.allowRepeat == false
      ? workflow.originalSwitchSpaceApplication : nil
    lazy var webAppOpen: Command.Application? = signatures.count == 2 && options?.allowRepeat == false
      ? workflow.originalSwitchSpaceWebApp : nil
    lazy var wrapper: ConfigurationFile.WrapperOpen? = !group.hasApplicationScope && scope.supported &&
      options?.present == [.allowRepeat] && options?.allowRepeat == false
      ? workflow.validWrapperOpen : nil
    lazy var functionBridge: Bool = wrapper?.isOrdinary == true && root.workflowSignature.flags == CGEventFlags
      .maskSecondaryFn.rawValue &&
      (2 ... 3).contains(signatures.count) && signatures.dropFirst().allSatisfy {
        $0.workflowSignature.flags == 0 || $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue
      }

    lazy var webBridge: Bool = wrapper?.isOrdinary == false && signatures.count == 2 && shortcuts.count == 2 &&
      !shortcuts[0].modifiers.isEmpty && shortcuts[1].modifiers.isEmpty && signatures[0].keyCode != signatures[1]
      .keyCode
    /// v3 dispatches exact menu chords before its delay scheduler. Only a partial starts a hold.
    lazy var timedFunctionDelay: Int? = scope.supported && scope.bundle != nil && scope.claims.count == 1 &&
      source.keyboardOnly &&
      root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && (2 ... 3)
      .contains(shortcuts.count) &&
      signatures.count == shortcuts.count && Set(signatures.map(\.keyCode)).count == signatures.count &&
      source.knownChords &&
      options?.present.isSubset(of: [.allowRepeat, .holdDuration]) == true &&
      options?.validRepeat == true
      ? workflow.legacyLeaderDelay : nil
    lazy var timedFunctionMenu: Bool = (timedFunctionDelay ?? 0) > 0 && signatures.count == 2 &&
      signatures[1].workflowSignature.flags == CGEventFlags.maskShift.rawValue && workflow.originalMenuBar != nil
    lazy var tabLeaf: Bool = (timedFunctionDelay ?? 0) > 0 && signatures.count == 2 && shortcuts[1].modifiers
      .isEmpty && options?.present.contains(.allowRepeat) != true
    lazy var sheet: ImportedKeyboardRoute.SheetHandoff? = tabLeaf ||
      (
        (radioLeaf || (ordinaryScopedChord && !shortcuts[0].modifiers.isEmpty)) && options?.allowRepeat ==
          false
      )
      ? workflow.originalMenuButton(radio: radioLeaf, tab: tabLeaf) : nil
    lazy var searchKey: Data? = (timedFunctionDelay ?? 0) > 0 && signatures.count == 2 && shortcuts[1].modifiers
      .isEmpty &&
      options?.allowRepeat == false ? workflow.selectionSearchDigest(layout: owner.layout) : nil
    lazy var nestedMenu: Bool = (timedFunctionDelay ?? controlDelay ?? 0) > 0 && signatures.count == 3 && workflow
      .commands
      .count == 1 &&
      Set(signatures.map(\.keyCode)).count == 3 && shortcuts.dropFirst().allSatisfy(\.modifiers.isEmpty) &&
      options?.present.contains(.keepLastPartialMatch) != true && workflow.originalMenuBar != nil
    lazy var timedMenu: Bool = timedFunctionMenu || nestedMenu ||
      (scope.supported && scope.bundle != nil && options?.present.contains(.holdDuration) == true &&
        options?.present.isSubset(of: [.allowRepeat, .holdDuration]) == true &&
        ((shortcuts.count == 1 && !shortcuts[0].modifiers.isEmpty) ||
          (shortcuts.count == 2 && shortcuts.allSatisfy(\.modifiers.isEmpty))) &&
        (workflow.legacyLeaderDelay ?? 0) > 0 && workflow.originalMenuBar != nil)
    lazy var passthroughMenu: Bool = scope.supported && scope.bundle != nil && shortcuts.count == 1 &&
      options?.passthrough == true &&
      options?.present.isSubset(of: [.allowRepeat, .passthrough]) == true &&
      workflow.originalMenuBar != nil
    lazy var sharedMenuLeaf: Bool = !group.hasApplicationScope && shortcuts.count == 3 &&
      root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue &&
      shortcuts.dropFirst().allSatisfy(\.modifiers.isEmpty) && workflow.originalMenuBar != nil
    lazy var macro: ImportedKeyboardRoute.NavigationMacro? = !group.hasApplicationScope && !group.hasUserModes && group
      .legacyFields == nil && signatures
      .count == 1 &&
      root.workflowSignature.flags & CGEventFlags.maskCommand.rawValue != 0 &&
      options?.allowRepeat != true ? workflow.navigationMacro : nil
    lazy var switcher: Data? = !group.hasApplicationScope && !group.hasUserModes && group.legacyFields == nil &&
      signatures == [root, root] && root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue &&
      options?.allowRepeat == false ? workflow.windowSwitcherDigest : nil
    lazy var globalFunctionPair: Bool = !group.hasApplicationScope && signatures.count == 2 && signatures[0]
      .keyCode != signatures[1]
      .keyCode &&
      signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue } &&
      options?.present.isSubset(of: [.allowRepeat]) == true
    lazy var menu: Command
      .MenuBar? = ordinaryChord || scopedMenuSequence || timedMenu || passthroughMenu || sharedMenuLeaf ||
      globalFunctionPair ? workflow.originalMenuBar : nil
    lazy var noticeDigest: Data? = ordinaryScopedChord && !shortcuts[0].modifiers
      .isEmpty && options?.allowRepeat != true &&
      !group.hasUserModes && group.legacyFields == nil && workflow.commands.count > 1 ? workflow
      .originalNotifiedMenu?.digest : nil
    lazy var isMenu: Bool = menu != nil || noticeDigest != nil
    lazy var webSequence: Bool = signatures.count == 2 &&
      workflow.originalOpenDestination?.literalURL?.scheme == "https"
    lazy var repeatGeneratedSequence: Bool = options?.allowRepeat != false &&
      root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && signatures.last?.workflowSignature
      .flags == 0
    lazy var plainFunctionPath: Bool = (3 ... 4).contains(signatures.count) && root.workflowSignature
      .flags == CGEventFlags
      .maskSecondaryFn.rawValue &&
      signatures.dropFirst().allSatisfy { $0.workflowSignature.flags == 0 }
    lazy var leafBinding: ConfigurationDocument.Workflow = enabledLeaf()
    lazy var dismissalBridge: Data? = !plainFunctionPath && !group.hasApplicationScope && !group.hasUserModes && group
      .legacyFields == nil &&
      workflow.commands.first?.kind == "scriptCommand" ? workflow.dismissalBridgeDigest : nil
    lazy var functionLeaf: Bool = !group.hasApplicationScope && leafBinding.commands.count == 1 &&
      (leafBinding.commands[0].isKeyboardClaim || leafBinding.commands[0]
        .kind == "systemCommand" || dismissalBridge != nil) &&
      (plainFunctionPath || (signatures.count == 3 && options?.allowRepeat == false &&
          signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue }))
    lazy var bulkLeaf: Bool = isBulkLeaf()
    lazy var savedSystem: String? = signatures.count == 1 || bulkLeaf || buttonSequence ? workflow.originalSystemAction?
      .kind : nil
    lazy var lastApp: Bool = savedSystem == "activateLastApplication"
    lazy var canPeek: Bool = (ordinaryChord && !group.hasApplicationScope && !group.hasUserModes &&
      options?.allowRepeat == false &&
      root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue) ||
      (buttonSequence && signatures[1] == root)
    lazy var systemAction: String? = lastApp ? (canPeek ? savedSystem : nil) :
      (signatures.count == 1 || bulkLeaf ? savedSystem : nil)
    lazy var tidy: Command.WindowTidy? = !group.hasApplicationScope && !group.hasUserModes &&
      plainFunctionPath && signatures.count == 3 &&
      options?.allowRepeat == false ? workflow.originalWindowTidy : nil
    lazy var modeSwitch: ImportedKeyboardRoute.ModeSwitch? = resolveModeSwitch()
    lazy var timedNoRepeat: Bool = scope.supported && scope.bundle != nil &&
      options?.present == [.allowRepeat, .holdDuration] &&
      options?.allowRepeat == false && (workflow.legacyLeaderDelay ?? 0) > 0
    lazy var timedFunctionPath: Bool = timedNoRepeat && scope.claims.count == 1 && signatures.count == 2 &&
      root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && signatures[1].workflowSignature
      .flags == 0
    lazy var timedCycle: Bool = timedNoRepeat && scope.claims.count == 1 && signatures.count == 2 &&
      signatures[0].keyCode != signatures[1].keyCode &&
      signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue } &&
      (savedFocus?.kind == .moveFocusToNextWindowFront || savedFocus?.kind == .moveFocusToPreviousWindowFront) &&
      savedFocus?.meta.id == workflow.commands.first?.id && workflow.isOrdinaryOriginalKeyboardAction
    lazy var globalFunctionKey: Bool = globalFunctionPair && options?.allowRepeat == false
    lazy var repeatedChord: Bool = scopedMenuSequence && signatures == [root, root] && shortcuts.count == 2 &&
      root.workflowSignature.flags != 0 && options?.allowRepeat != false
    lazy var keyboardSequence: Command
      .KeyboardSequence? = functionLeaf || globalFunctionKey || repeatedChord ? leafBinding
      .originalGeneratedKeyboardSequence(
        layout: owner.layout,
        allowReturn: false,
      ) :
      scope.bundle != nil && signatures.count == 2 &&
      (repeatGeneratedSequence || (scope.claims.count == 1 && options?.allowRepeat == false))
      ? workflow.originalGeneratedKeyboardSequence(layout: owner.layout, allowReturn: !timedFunctionPath) : nil
    // Exact keyboard actions run before v3's hold scheduler. Keep the duration in the review.
    lazy var timedPlayback: Bool = timedNoRepeat && shortcuts.count == 1
    lazy var timedFunctionTap: Bool = timedFunctionPath && keyboardSequence != nil && keyboardSequence?.meta
      .id == workflow
      .commands.first?.id
    lazy var playback: Command.KeyboardSequence? = resolvePlayback()
    lazy var sharedOutput: Command.KeyboardSequence? = scope.supported && shortcuts.count == 2 && signatures
      .count == 2 &&
      signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue } &&
      options?.present.isSubset(of: [.allowRepeat]) == true &&
      ((scope.bundle != nil && options?.allowRepeat == false) ||
        (!group.hasApplicationScope && options?.allowRepeat != false))
      ? workflow.originalMultiKeyPlayback(layout: owner.layout) : nil
    lazy var newWindow: (Command.KeyboardSequence, Command.WindowTiling.Kind)? = scope.bundle != nil && scope.claims
      .count == 1 && signatures.count == 2 &&
      options?.present.isSubset(of: [.allowRepeat]) == true &&
      options?.allowRepeat != true &&
      signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue }
      ? workflow.originalNewWindowTiling(layout: owner.layout) : nil
    lazy var globalOpenSequence: Bool = !group.hasApplicationScope && webSequence
    lazy var sharedDestinationSequence: Bool = webSequence || webAppOpen != nil || webBridge || keyboardSequence !=
      nil ||
      newWindow != nil || sharedPair
    lazy var folderSequence: Bool = signatures.count == 3 && workflow.originalFolderOpenDestination != nil
    lazy var applicationMenu: ImportedKeyboardRoute.ApplicationMenu? = signatures.count == 2 &&
      !group.hasApplicationScope ? workflow.originalApplicationMenu : nil
    lazy var applicationScript: ImportedKeyboardRoute.ApplicationScript? = signatures.count == 2 &&
      !group.hasApplicationScope && options?.present == [.allowRepeat] && options?.allowRepeat == false
      ? workflow.originalApplicationScript : nil
    lazy var applicationSequence: Bool = functionBridge || applicationMenu != nil ||
      applicationScript != nil ||
      (signatures.count > 1 && workflow.originalApplicationSequenceOpen != nil)
    // v3 never repeats a workflow containing an application action, even when allowRepeat is omitted.
    lazy var ordinaryHandoff: Bool = applicationMenu.map { pair in
      let app = pair.open.application
      guard !shortcuts[0].modifiers.isEmpty, options?.present.contains(.allowRepeat) != true,
            !ConfigurationDocument.Workflow.isSavedWebApp(app.bundleIdentifier),
            !GuardedApplicationLaunch.requiresWebAppIdentity(app.bundleIdentifier) else { return false }

      let registration = GuardedApplicationLaunch.Registration(url: URL(filePath: app.path))
      return registration.info["LSTemplateApplication"] == nil && registration.bundleExecutable != nil
    } ?? false
    lazy var sharedApp: Bool = applicationSequence && !group.hasApplicationScope &&
      (options?.allowRepeat == false || ordinaryHandoff)
    lazy var openDestination: Bool = folderSequence || globalOpenSequence ||
      (signatures.count == 1 && workflow.originalOpenDestination != nil)
  }
}

extension ConfigurationFile.LegacyKeyboardCompiler.ClaimCandidate {
  var group: ConfigurationDocument.Group { source.group }
  var workflow: ConfigurationDocument.Workflow { source.workflow }
  var scope: ConfigurationDocument.Group.KeyboardScope { source.scope }
  var options: KeyboardTriggers.ClaimOptions? { source.options }
  var shortcuts: [KeyboardTriggers.SavedShortcut] { source.shortcuts }
  var signatures: [KeyboardTriggers.Signature] { source.signatures }
  var root: KeyboardTriggers.Signature { source.root }
  var sameModifiers: Bool { source.sameModifiers }
  @inline(never) func collect() {
    if owner.shellOnly {
      compileShellRoute()
    } else if !compileSpecialRoute(), let ordinaryFields = ordinaryRouteFields() {
      compileOrdinaryRoute(ordinaryFields)
      if !classifyPrefix(ordinaryFields) { classifyPlayback(ordinaryFields) }
    }
    recordClaims()
  }
}
