import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler.ClaimCandidate {
  @inline(never) func recordClaims() {
    let snapshots = ConfigurationFile.LegacyKeyboardCompiler.Snapshots(
      route,
      workflow.importedKeyboardRoute,
      workflow.reviewedLayoutConversion?.globalFallback,
    )
    for bundle in scope.claims {
      recordClaim(bundle, snapshots: snapshots)
    }
  }

  private func recordClaim(_ bundle: String?, snapshots: ConfigurationFile.LegacyKeyboardCompiler.Snapshots) {
    owner.claims[root, default: []].append(.init(
      id: workflow.id,
      bundle: bundle,
      path: signatures.count == shortcuts.count ? signatures : nil,
      preferred: owner.preferred.contains(group.id),
      eligibleScope: scope.supported && scope.claims.count == 1,
      hasExactScope: scope.supported || scope.excluded != nil,
      snapshots: snapshots,
      direct: !isMenu && !sharedDestinationSequence &&
        !(text != nil && signatures.count > 1),
      literalShell: owner.shellOnly && route != nil && workflow.commands.first?
        .editableLiteralInlineShell != nil,
      hasScript: owner.shellOnly && workflow.commands
        .contains { $0.kind == "scriptCommand" },
      scriptPair: group.rule == nil && incomingPath?
        .count == 2 && fields?["allowRepeat"] as? Bool == false &&
        workflow.commands.count == 1 && workflow.commands.first?
        .kind == "scriptCommand",
      fixedOutput: workflow.commands.first?.fixedKeyboardOutput == true,
      scopedTerminal: savedFocus != nil || button != nil || predicate !=
        nil || sheet != nil || resize != nil ||
        ((hide != nil || pair != nil || text != nil) && signatures
          .count == 1),
      globalOpen: globalOpenSequence && fields?["holdDuration"] == nil,
      sharedDestination: sharedDestinationSequence ||
        (sharedApp && signatures.count == 2) ||
        (text != nil && signatures.count == 2),
      functionDestination: folderSequence ||
        (applicationSequence && signatures.count == 2) ||
        (sharedApp && signatures.count == 3),
      applicationDestination: applicationSequence && signatures
        .count == 2,
      plainPrefix: fields.map { Set($0.keys).isSubset(of: [
        "shortcuts",
        "allowRepeat",
      ]) } == true,
      delayedGlobalPair: delayedGlobalPair,
      timedFunctionDelay: timedFunctionDelay,
      controlDelay: controlDelay,
      keepsControlPrefix: fields?["keepLastPartialMatch"] as? Bool ==
        true,
      allowsRepeat: fields?["allowRepeat"] as? Bool != false,
      unconditional: group.userModes == nil,
      isMenu: isMenu,
    ))
  }

  private var delayedGlobalPair: Bool {
    group.rule == nil && shortcuts
      .count == 2 && fields?["holdDuration"] != nil &&
      envelope.count == 1 && workflow.legacyLeaderDelay != nil &&
      fields.map { Set($0.keys).isSubset(of: [
        "shortcuts",
        "allowRepeat",
        "holdDuration",
      ]) } == true
  }
}
