import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import HostInput
import KeyboardTriggers
import KeyCodeSystem
import MachPortSystem
import OSLog

@MainActor
final class KeyboardActivation {
  static let syntheticSignature: Int64 = 0x4B43_5634
  nonisolated static let sequenceTimeout = Duration.milliseconds(750)
  let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "KeyboardActivation")
  let startedAt = ContinuousClock.now
  var tap: MachPortSystem.EventTap?
  var tapGeneration: UInt64 = 0
  var matchedForDiagnostics: String?
  var bindingRecovery: Task<Void, Never>?
  var restoreKeyboardBindings: (() -> Void)?
  var cacheOriginalRoutes: ((ServiceRunner.OriginalRoutes) -> Void)?
  var sessionActive: () -> Bool = { false }
  var tapIntercepts = false
  var applicationObserver: NSObjectProtocol?
  var peekBoundaries: [NSObjectProtocol] = []
  var isRemapping = false
  var remapDisruption: (@MainActor (MachPortSystem.EventTap.Disruption) -> Void)?
  var invalidateHold: (() -> Void)?
  var binding: Binding?
  var peek: Peek?
  var lastAppIDs: Set<String> = []
  var switchLastApp: Peek.LastApplication?
  var pending: Task<Void, Never>?
  var repeatWorkflowIDs: Set<String> = []
  var pendingReplay = false
  var dispatchGeneration: UInt64 = 0
  var staticTextIDs: Set<String> = []
  var textSearch: Task<Void, Never>?
  var reviewedAppleScriptTasks: [UUID: Task<Void, Never>] = [:]
  var desktopIDs: Set<String> = []
  var menuIDs: Set<String> = []
  var guardedInputIDs: Set<String> = []
  var requiredModes: [String: LegacyUserModeState.Key] = [:]
  var inactiveModeIDs: Set<String> = []
  var inactiveFallbacks: [String: (
    mode: LegacyUserModeState.Key,
    route: ConfigurationFile.ImportedKeyboardRoute,
  )] = [:]
  var runInactive: (@MainActor (String, NSRunningApplication, UUID) async -> Void)?
  var modeOverrides: [String: String] = [:]
  var modeActivation: ((LegacyUserModeState.Key, Bool) -> UUID?)?
  var pinnedWindowIDs: Set<String> = []
  var resizeIDs: Set<String> = []
  var macroIDs: Set<String> = []
  var repeatableInputIDs: Set<String> = []
  var menuContinuations: [String: [String]] = [:]
  var heldFocusIDs: Set<String> = []
  var desktopPending = false
  var heldFocusPending = false
  var nextDesktops: [String] = []
  var original = OriginalInput()
  var rebinding = OriginalRebinding()
  var replacementDowns: [PeekKey: ReplacementDown] = [:]
  var releasedReplacementSources: Set<PeekKey> = []
  var runningReplacementApplication: (pid_t) -> NSRunningApplication? = NSRunningApplication.init(processIdentifier:)
  var importedSession: KeyboardTriggers.OriginalKeyboardSession?
  var sharedSession: KeyboardTriggers.SequenceSession?
  var newWindowIncomingSession: KeyboardTriggers.SequenceSession?
  var incomingSession: KeyboardTriggers.SequenceSession?
  var guardedStandaloneIDs: Set<String> = []
  var sharedDestinations: [String: ConfigurationDocument.Workflow] = [:]
  var sharedApplicationOpens: [String: Command.Application] = [:]
  var reportApplicationFailure: (@MainActor (String, Command.Application) -> Void)?
  var playbackRoutes: [String: ConfigurationFile.ImportedKeyboardRoute] = [:]
  var importedHoldTarget: (app: NSRunningApplication, keyboardType: Int64)?
  var importedHoldRoots: Set<KeyboardTriggers.Signature> = []
  var guardedHoldRoots: [KeyboardTriggers.Signature: [ConfigurationFile.ImportedKeyboardRoute]] = [:]
  var importedHoldIDs: Set<String> = []
  var originalLayout: KeyCodeSystem.Layout.LegacyShortcutLookup?
  var shellBindingRevision: ShellBindingRevision?
  var shellReviews: [KeyboardTriggers.Signature: [(String, InlineShellApproval.Review)]] = [:]
  var sharedShellReviews: [String: InlineShellApproval.Review] = [:]
  var sharedShellTarget: ShellTarget?
  struct ShellPrefix {
    let key: KeyboardTriggers.Signature
    let app: NSRunningApplication
    let keyboardType: Int64
    let started: ContinuousClock.Instant
  }

  var shellPrefix: ShellPrefix?
  var runShell: RunShell?
  var canRunShell: (() -> Bool)?
  var shellPress: PeekKey?
  var directPresses: DirectPresses?
  var importedExecutableIDs: Set<String> = []
  var executablePresses: [ExecutablePress]?
  var previousShellKey: KeyboardTriggers.Signature?
  var scopedScriptRoots: Set<KeyboardTriggers.Signature> = []
  var previousShellTarget: (app: NSRunningApplication, time: ContinuousClock.Instant)?
  var leader = LeaderInput()
  var leaderTarget: NSRunningApplication?
  var pressedLeader: PeekKey?
  var heldRoots: Set<KeyboardTriggers.Signature> = []
  var heldQueue: [(id: String, target: NSRunningApplication)] = []
  var runningHeldWorkflow = false
  var repeatableLeaders: Set<String> = []
  var heldRepeats: [PeekKey: HeldRepeat] = [:]
  var playbackEdges: [PeekKey: PlaybackEdges.Held] = [:]
  var leaderTimeout: Task<Void, Never>?
  var leaderDeadline: ContinuousClock.Instant?
  var sequenceNow: () -> ContinuousClock.Instant = { .now }
  let replayPoster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil,
    syntheticSignature: syntheticSignature,
  )

  typealias RemapTapFactory = (
    Int64,
    @escaping (MachPortSystem.InterceptedEvent) -> MachPortSystem.EventDisposition,
    @escaping (MachPortSystem.EventTap.Disruption) -> Void,
  ) -> MachPortSystem.EventTap
  let makeRemapTap: RemapTapFactory
  var makeBindingTap: (MachPortSystem.TapConfiguration) -> RemapTapFactory = { configuration in
    { .init(configuration: configuration, syntheticSignature: $0, handler: $1, onDisruption: $2) }
  }

  let playbackDelivery: () -> HostInput.KeystrokeDelivery
  var presentNotification: @MainActor (String, SavedCommandNotification.Event) -> Bool = SavedCommandNotification()
    .present
  let postPlaybackEvent: (CGEvent, NSRunningApplication, HostInput.KeystrokeDelivery) -> Void

  let frontmost: () -> NSRunningApplication?
  let canPost: () -> Bool
  let hasAccess: () -> Bool
  let frontWindow: (pid_t) -> CGWindowID?
  let secureInput: () -> Bool
  let postReplay: (CGEvent, pid_t) -> Void

  init(
    makeRemapTap: @escaping RemapTapFactory = {
      .init(
        configuration: .init(
          eventMask: MachPortSystem.TapConfiguration
            .keyboardEventMask | (1 << NSEvent.EventType.systemDefined.rawValue) | pointerEventMask,
        ),
        syntheticSignature: $0,
        handler: $1,
        onDisruption: $2,
      )
    },
    frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
    canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
    hasAccess: @escaping () -> Bool = { CGPreflightListenEventAccess() && AXIsProcessTrusted() },
    secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
    frontWindow: @escaping (pid_t) -> CGWindowID? = { pid in
      // Snapshot stacking order without asking the target app for AX data inside the tap.
      let rows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID,
      ) as? [[String: Any]]
      return rows?.first {
        $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
      }?[kCGWindowNumber as String] as? CGWindowID
    },
    postReplay: @escaping (CGEvent, pid_t) -> Void = { $0.postToPid($1) },
    playbackDelivery: @escaping () -> HostInput.KeystrokeDelivery = { .systemWide },
    postPlaybackEvent: @escaping (CGEvent, NSRunningApplication, HostInput.KeystrokeDelivery)
      -> Void = { event, target, delivery in
        switch delivery {
        case .systemWide: event.post(tap: .cghidEventTap)
        case .originalApp: event.postToPid(target.processIdentifier)
        }
      },
  ) {
    self.frontmost = frontmost
    self.makeRemapTap = makeRemapTap
    self.canPost = canPost
    self.hasAccess = hasAccess
    self.frontWindow = frontWindow
    self.secureInput = secureInput
    self.postReplay = postReplay
    self.playbackDelivery = playbackDelivery
    self.postPlaybackEvent = postPlaybackEvent
  }

  var isRemappingTapEnabled: Bool { isRemapping && tap?.isEnabled == true }
}
