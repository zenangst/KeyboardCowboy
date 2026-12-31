import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationFile {
  /// Review snapshot. The Service reconstructs it from the binding and current layout before use.
  struct ImportedKeyboardRoute: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Sendable {
      public let display: String
      public let code: UInt16
      public let flags: UInt64

      public var signature: KeyboardTriggers.Signature { .init(keyCode: code, flags: flags) }
    }

    public internal(set) var keys: [Key]
    public let bundleIdentifier: String?
    public internal(set) var additionalBundleIdentifiers: [String]?
    public var allowedBundles: [String] {
      (bundleIdentifier.map { [$0] } ?? []) + (additionalBundleIdentifiers ?? [])
    }

    public func matchesScope(_ bundle: String) -> Bool {
      (allowedBundles.isEmpty || allowedBundles.contains(bundle)) && excludedBundleIdentifiers?.contains(bundle) != true
    }

    /// A saved key and scope can match a review with resolver-added precedence guards.
    public func matchesPlainClaim(of reviewed: Self) -> Bool {
      var plain = Self(keys: keys, bundleIdentifier: bundleIdentifier)
      plain.additionalBundleIdentifiers = additionalBundleIdentifiers
      plain.excludedBundleIdentifiers = excludedBundleIdentifiers
      guard self == plain else { return false }

      plain.guardedPrecedingKeys = reviewed.guardedPrecedingKeys
      return plain == reviewed
    }

    public internal(set) var excludedBundleIdentifiers: [String]?
    public internal(set) var replacement: Key?
    public internal(set) var replacementNotification: Command.Metadata?
    public internal(set) var suppressForwardedRepeats: Bool?
    public internal(set) var keyTap: Key?
    public internal(set) var generatedKeyboardSequence: Command.KeyboardSequence?
    public internal(set) var reviewedButton: Command.UIElement?
    public internal(set) var buttonPredicate: Command.UIElement.ButtonPredicate?
    var buttonPredicateDigest: Data?
    /// Keep the two commands out of each inline route copy on the compiler's worker stack.
    public final class SheetHandoff: Codable, Equatable, Sendable {
      public let menu: Command.MenuBar
      public let button: Command.UIElement
      public var tabTitle: String? { button.role == .wildcard ? menu.namedPath?.last : nil }

      init(menu: Command.MenuBar, button: Command.UIElement) {
        self.menu = menu
        self.button = button
      }

      public static func == (lhs: SheetHandoff, rhs: SheetHandoff) -> Bool {
        lhs.menu == rhs.menu && lhs.button == rhs.button
      }
    }

    public internal(set) var sheetHandoff: SheetHandoff?
    public internal(set) var modeSwitch: ModeSwitch?
    public internal(set) var windowSwitcherDigest: Data?
    public struct NavigationMacro: Codable, Equatable, Sendable {
      public let remove: Bool
      let digest: Data
    }

    public internal(set) var navigationMacro: NavigationMacro?
    public internal(set) var reviewedTidy: Command.WindowTidy?
    public internal(set) var followUpButton: Command.UIElement?
    public internal(set) var reviewedResize: Command.WindowManagement?
    public internal(set) var remainingResizes: [Command.WindowManagement]?
    public internal(set) var disableModeID: String?
    public internal(set) var requiredModeID: String?
    /// As with SheetHandoff, keep the payload out of the compiler's worker stack.
    public final class DesktopFallback: Codable, Equatable, Sendable {
      public let action: ConfigurationDocument.CommandRow.NavigationAction
      public let inactiveModeID: String
      let archiveDigest: Data

      init(action: ConfigurationDocument.CommandRow.NavigationAction, inactiveModeID: String, archiveDigest: Data) {
        self.action = action
        self.inactiveModeID = inactiveModeID
        self.archiveDigest = archiveDigest
      }

      public static func == (lhs: DesktopFallback, rhs: DesktopFallback) -> Bool {
        lhs.action == rhs.action && lhs.inactiveModeID == rhs.inactiveModeID && lhs.archiveDigest == rhs.archiveDigest
      }
    }

    public internal(set) var desktopFallback: DesktopFallback?
    public final class ModeLaunch: Codable, Equatable, Sendable {
      public let ownerID: String
      public let action: ConfigurationDocument.CommandRow.NavigationAction
      public let output: Key
      public let applications: [String]
      let digest: Data

      init(
        ownerID: String,
        action: ConfigurationDocument.CommandRow.NavigationAction,
        output: Key,
        applications: [String],
        digest: Data,
      ) {
        self.ownerID = ownerID
        self.action = action
        self.output = output
        self.applications = applications
        self.digest = digest
      }

      public static func == (lhs: ModeLaunch, rhs: ModeLaunch) -> Bool {
        lhs.ownerID == rhs.ownerID && lhs.action == rhs.action && lhs.output == rhs.output &&
          lhs.applications == rhs.applications && lhs.digest == rhs.digest
      }
    }

    public internal(set) var modeLaunch: ModeLaunch?
    public var isStandalonePlayback: Bool { keys.count == 1 && generatedKeyboardSequence != nil }
    public var isScopedNotifiedPlayback: Bool {
      isStandalonePlayback && !allowedBundles.isEmpty && excludedBundleIdentifiers == nil &&
        dispatchesRepeat != true && playbackHoldDuration == nil && prefixHoldMilliseconds == nil &&
        claimsSharedPrefix != true && guardedSharedPlayback != true && requiredModeID == nil && replacement == nil &&
        generatedKeyboardSequence?.meta.notification != nil
    }

    public internal(set) var playbackHoldDuration: Double?
    public internal(set) var guardedSharedPlayback: Bool?
    public var usesPlaybackEdges: Bool {
      dispatchesRepeat == true && (isStandalonePlayback || guardedSharedPlayback == true)
    }

    public internal(set) var newWindowTiling: Command.WindowTiling.Kind?
    public internal(set) var newWindowIncomingPath: [Key]?
    public internal(set) var dispatchesRepeat: Bool?
    public internal(set) var menuHoldDuration: Double?
    public internal(set) var menuPassthrough: Bool?
    public internal(set) var sharedMenuLeaf: Bool?
    public internal(set) var switchSpaceBundleIdentifier: String?
    public internal(set) var application: Command.Application?
    public var isStandaloneHide: Bool { keys.count == 1 && application?.action == .hide }
    public internal(set) var relocatedOpen: RelocatedOpen?
    public internal(set) var wrapperOpen: WrapperOpen?
    public var isApplicationBridgeLeaf: Bool { wrapperOpen != nil && keys.count == 3 }
    public internal(set) var applicationMenu: ApplicationMenu?
    public internal(set) var applicationScript: ApplicationScript?
    public internal(set) var textDigest: Data?
    public internal(set) var keyboardPairDigest: Data?
    public internal(set) var concurrentMenus: Bool?
    public internal(set) var concurrentMenuKey: Bool?
    public internal(set) var concurrentSelection: Bool?
    public internal(set) var serialSelectionSearch: Bool?
    public internal(set) var concurrentKeys: Bool?
    public internal(set) var searchFieldText: String?
    public internal(set) var reopenPath: String?
    /// Retained for round-tripping old review markers; never projected for execution.
    public internal(set) var appFocus: ConfigurationDocument.ArchivedAppFocus?
    public internal(set) var systemAction: String?
    public var peeksLastApplication: Bool { systemAction == "activateLastApplication" }
    public internal(set) var overridesFunctionPrefix: Bool?
    public internal(set) var windowFocusKind: Command.WindowFocus.Kind?
    // Keep bridge payloads off the recursive route compiler's worker stack.
    public final class FocusBridge: Codable, Equatable, Sendable {
      public struct Incoming: Codable, Equatable, Sendable {
        public let prefix: Key
        public let bundle: String?
      }

      public let digest: Data
      public let incoming: [Incoming]

      init(digest: Data, incoming: [Incoming]) {
        self.digest = digest
        self.incoming = incoming
      }

      public static func == (lhs: FocusBridge, rhs: FocusBridge) -> Bool {
        lhs.digest == rhs.digest && lhs.incoming == rhs.incoming
      }
    }

    public internal(set) var focusBridge: FocusBridge?
    public final class SpaceBridge: Codable, Equatable, Sendable {
      public let action: ConfigurationDocument.CommandRow.NavigationAction
      let digest: Data

      init(action: ConfigurationDocument.CommandRow.NavigationAction, digest: Data) {
        self.action = action
        self.digest = digest
      }

      public static func == (lhs: SpaceBridge, rhs: SpaceBridge) -> Bool {
        lhs.action == rhs.action && lhs.digest == rhs.digest
      }
    }

    public internal(set) var spaceBridge: SpaceBridge?
    public internal(set) var prefixHoldMilliseconds: Int?
    public internal(set) var leaderKey: Bool?
    public internal(set) var guardedPrecedingKeys: [Key]?
    public internal(set) var scopedScriptPrefixes: [String: Key]?
    public internal(set) var guardedIncomingPaths: [[Key]]?
    public internal(set) var claimsSharedPrefix: Bool?
    public internal(set) var isolatedShellContinuations: [Key]?

    public func sharedShellRule(
      _ rule: KeyboardTriggers.Rule, requiresOwner: Bool = false,
    ) -> KeyboardTriggers.Rule {
      guard !rule.isAvailable, claimsSharedPrefix == true,
            rule.holdDuration == prefixHoldMilliseconds.map({ .milliseconds($0) }),
            rule.allowedBundleIdentifiers == Set(allowedBundles),
            rule.disallowedBundleIdentifiers == Set(excludedBundleIdentifiers ?? []),
            rule.signature == keys.first?.signature,
            rule.continuation == keys.dropFirst().map(\.signature) else { return rule }

      return .init(
        workflowID: rule.workflowID, signature: rule.signature,
        allowedBundleIdentifiers: rule.allowedBundleIdentifiers,
        disallowedBundleIdentifiers: rule.disallowedBundleIdentifiers,
        continuation: rule.continuation, allowRepeat: false, holdDuration: rule.holdDuration,
        requiresOwnedPrefix: requiresOwner || !rule.allowedBundleIdentifiers.isEmpty,
      )
    }

    /// A scoped grant must not make previously unreachable global leaves runnable.
    public func isolatedShellRules(for reservation: KeyboardTriggers.Rule) -> [KeyboardTriggers.Rule] {
      guard let blocked = isolatedShellContinuations, !blocked.isEmpty, let bundleIdentifier, keys.count == 2,
            !reservation.isAvailable, reservation.allowedBundleIdentifiers == [bundleIdentifier],
            reservation.signature == keys[0].signature,
            reservation.continuation == [keys[1].signature] else { return [] }

      return ([keys[1]] + blocked).enumerated().map { index, leaf in
        .init(
          workflowID: reservation.workflowID,
          signature: reservation.signature,
          allowedBundleIdentifiers: [bundleIdentifier],
          continuation: [leaf.signature],
          allowRepeat: false,
          isAvailable: index == 0,
        )
      }
    }

    public internal(set) var sharedDismissal: Command.Metadata?
    public internal(set) var sharedOpenNotification: Command.Metadata?
    public internal(set) var sharedOpenNotificationDetails: Command.Metadata?
    public internal(set) var dismissalBridgeDigest: Data?
    public internal(set) var menuNoticeDigest: Data?
    public internal(set) var retainWhileModifierHeld: Bool?
    public internal(set) var requiredSharedContinuations: [String]?
    public internal(set) var requiredSharedPrecedingKey: Key?

    func expandsMenuScope(of saved: Self) -> Bool {
      guard sharedMenuLeaf == true,
            Set(excludedBundleIdentifiers ?? []).isStrictSubset(of: Set(saved.excludedBundleIdentifiers ?? []))
      else { return false }

      var previous = self
      previous.excludedBundleIdentifiers = saved.excludedBundleIdentifiers
      return previous == saved
    }
  }
}
