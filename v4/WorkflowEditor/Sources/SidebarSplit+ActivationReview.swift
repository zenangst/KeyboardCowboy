import Accessibility
import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  struct ActivationReviewSheet: View {
    private enum ReviewRow: Hashable {
      case workflow(String), peek(String), legacy(Int), noWorkflows, noLegacyTriggers
    }

    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    @State private var layout: KeyCodeSystem.Layout?
    @State private var selectedRow: ReviewRow?
    @FocusState private var isReviewFocused: Bool
    let draft: EditorConfiguration.ActivationDraft

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("Review Configuration Activation")
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
          .accessibilityHeading(.h1)
        Text("Approval applies to the entire configuration file. It does not run anything now.")
        reviewList
          .focused($isReviewFocused)
          .frame(height: 250)
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { dismiss() }
            .keyboardShortcut(.cancelAction)
          Button("Approve Configuration") { approve() }
        }
        .disabled(saving)
      }
      .padding(20)
      .frame(width: 490)
      .defaultFocus($isReviewFocused, true)
      .interactiveDismissDisabled(saving)
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    private var reviewList: some View {
      let peekRoutes = draft.review.keyboardActivations.filter { $0.peek != nil }
      return List(selection: $selectedRow) {
        if !draft.review.keyboardOnlyWorkflows.isEmpty {
          Section("Keyboard only") {
            ForEach(draft.review.keyboardOnlyWorkflows, id: \.id) { workflow in
              runnableWorkflow(workflow)
                .accessibilityElement(children: .combine)
                .tag(ReviewRow.workflow(workflow.id))
            }
          }
        }
        Section {
          if draft.review.runnableWorkflows.isEmpty {
            Text("No workflows are available to run manually.").tag(ReviewRow.noWorkflows)
          }
          ForEach(draft.review.runnableWorkflows, id: \.id) { workflow in
            runnableWorkflow(workflow)
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.workflow(workflow.id))
          }
        } header: {
          Text("Available to run manually").accessibilityHeading(.h2)
        }
        if !peekRoutes.isEmpty {
          Section {
            ForEach(peekRoutes, id: \.workflowID) { route in
              VStack(alignment: .leading) {
                Text(route.workflowName)
                if let target = route.peek?.application.bundleIdentifier {
                  Text("Peek at \(target).").font(.caption)
                }
                keyboardChord(route)
              }
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.peek(route.workflowID))
            }
          } header: {
            Text("Keyboard Peek").accessibilityHeading(.h2)
          }
        }
        Section {
          if draft.review.legacyTriggerWorkflows.isEmpty {
            Text("No preserved legacy trigger or shortcut data.").tag(ReviewRow.noLegacyTriggers)
          }
          // Legacy workflow IDs can repeat; positions are stable in this immutable review draft.
          ForEach(draft.review.legacyTriggerWorkflows.indices, id: \.self) { index in
            workflowName(draft.review.legacyTriggerWorkflows[index])
              .accessibilityElement(children: .combine)
              .tag(ReviewRow.legacy(index))
          }
        } header: {
          Text("Legacy triggers and shortcuts stay inactive").accessibilityHeading(.h2)
        }
      }
      .listStyle(.plain)
      .accessibilityLabel("Activation review details")
    }

    private func runnableWorkflow(_ workflow: ConfigurationFile.ActivationReview.Workflow) -> some View {
      VStack(alignment: .leading) {
        workflowName(workflow)
        if let route = workflow.importedKeyboardRoute {
          if let mapping = workflow.reviewedLayoutConversion {
            Text("Keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).").font(.caption)
            Text(
              """
              Converted \(mapping.output ? "output" : "trigger") from \(mapping.sourceID): \(mapping.original) → \
              \(mapping.destination) (physical code \(mapping.code)). Only active on the reviewed destination layout.
              """
            )
            .font(.caption)
            if let fallback = mapping.globalFallback {
              Text("Overrides \(fallback.name) in \(fallback.bundle) only. The global shortcut still runs elsewhere.")
                .font(.caption)
            }
          } else {
            Text("Original keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).")
              .font(.caption)
          }
          if let review = route.wrapperOpen {
            if route.isApplicationBridgeLeaf {
              Text("Requires an independently active prefix. Replaces only this shortcut’s automatic script proposal.")
                .font(.caption)
            } else {
              Text("Consumes the first key as a prefix.").font(.caption)
            }
            Text(
              """
              Opens \(review.wrapper.path) with Switch Space once per press in \(route.scopeDescription). No repeat, \
              release action or shell approval.
              """
            )
            .font(.caption)
            if let path = review.original { Text("Replaces \(path) for this shortcut only.").font(.caption) }
          } else if let review = route.relocatedOpen {
            Text(
              """
              Keyboard only in \(route.scopeDescription): opens \(review.command.application.bundleIdentifier) at \
              \(review.command.application.path) instead of \(review.original). The manual command stays unchanged.
              """
            )
            .font(.caption)
          } else if let launch = route.modeLaunch, let mode = route.requiredModeID {
            Text(
              """
              Only while session mode \(mode) is active: replaces the Desktop shortcut, sends \(launch.output.display) \
              twice, then opens these apps in order unless already running. No repeat or release action.
              """
            )
            .font(.caption)
            Text(launch.applications.joined(separator: "\n")).font(.caption)
            Text("Requires the reviewed Desktop owner. When the mode is off, its shortcut is unchanged.").font(.caption)
          } else if let fallback = route.desktopFallback {
            switch fallback.action {
            case let .desktop(number): Text("Switches to Desktop \(number) once.").font(.caption)
            case let .moveWindowToDesktop(number): Text("Moves the focused window to Desktop \(number) and follows it.")
              .font(.caption)
            default: EmptyView()
            }
            Text(
              """
              Uses native navigation, not the saved script. While session mode \(fallback.inactiveModeID) is active, \
              passes through unless a separate mode override is reviewed. No script access is granted.
              """
            )
            .font(.caption)
          } else if route.suppressForwardedRepeats == true {
            Text(
              "Suppresses repeats of a forwarded key in \(route.scopeDescription). Existing sequences take priority."
            )
            .font(.caption)
          } else if let replacement = route.replacement {
            let cadence = route.dispatchesRepeat == true ? "dispatches replacement repeats" : "suppresses repeats"
            Text(
              "Rewrites the key press and release to \(replacement.display) in \(route.scopeDescription); \(cadence)."
            )
            .font(.caption)
            if let notification = route.replacementNotification {
              Text("Shows one Notification, “\(notification.name)”, on the initial press only.").font(.caption)
            }
          } else if let tap = route.keyTap {
            Text("Sends \(tap.display) once in \(route.scopeDescription).").font(.caption)
          } else if let delay = route.prefixHoldMilliseconds, route.claimsSharedPrefix == true,
                    route.textDigest != nil {
            Text(
              """
              Hold the first key for \(delay) ms before changing modifiers. The keypad shortcut inserts literal text \
              once in \(route.scopeDescription). Early taps replay; other saved branches stay reserved.
              """
            )
            .font(.caption)
          } else if let delay = route.prefixHoldMilliseconds, route.claimsSharedPrefix == true,
                    route.windowFocusKind != nil {
            Text(
              """
              Hold the first key for \(delay) ms to cycle windows in \(route.scopeDescription). Releasing it earlier \
              replays the original tap.
              """
            )
            .font(.caption)
          } else if let macro = route.navigationMacro {
            Text(
              macro.remove
                ? """
                Opens Delete Navigation Macro. Choose a slot and confirm deletion for the current app. No global slot \
                shortcuts.
                """
                :
                """
                Opens Navigation Macros. Unlike v3, only arrow and Shift-arrow steps entered in the panel can be \
                saved. Play explicitly in the original window. Slots are app-specific, in memory only, and cleared on \
                pause or configuration change.
                """
            )
            .font(.caption)
          } else if route.windowSwitcherDigest != nil {
            Text(
              """
              Opens Window Switcher under an already active prefix. Only visible standard windows are listed. Use ↑ or \
              ↓ to select, Return to switch, Escape to cancel. Unlike v3, no app search, quit, or tiling.
              """
            )
            .font(.caption)
          } else if let pair = route.modeSwitch {
            Text(
              """
              In \(route.scopeDescription), toggles session mode \(pair.toggleID), then disables \(pair.disableID). \
              Shows one Notification. Uses an already active prefix without an extra hold. Disabled commands stay off.
              """
            )
            .font(.caption)
          } else if let mode = route.disableModeID {
            Text("Passes Escape through in \(route.scopeDescription). Disables only the active session mode \(mode).")
              .font(.caption)
          } else if let resize = route.reviewedResize {
            let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
            Text("Resizes only the original focused window in \(route.scopeDescription); \(cadence).").font(.caption)
            if route.remainingResizes != nil {
              Text("Checks all four edges in saved order and applies one final frame.").font(.caption)
            }
            ForEach([resize] + (route.remainingResizes ?? []), id: \.meta.id) { command in
              switch command.kind {
              case let .increaseSize(distance, direction, padding, constrained):
                Text(
                  """
                  Grows the \(direction.rawValue) edge by \(distance) pt. \
                  \(constrained ? "Requires the window to fit within \(padding) pt margins." : "Unconstrained.")
                  """
                )
                .font(.caption)
              case let .decreaseSize(distance, direction, _):
                Text("Shrinks by \(distance) pt using the saved \(direction.rawValue) direction.").font(.caption)
              default: EmptyView()
              }
            }
          } else if let handoff = route.sheetHandoff, let tab = handoff.tabTitle,
                    let delay = route.prefixHoldMilliseconds {
            Text(
              """
              Hold the first key for \(delay) ms under an independently approved prefix in \(route.scopeDescription). \
              Runs the menu once only if “\(tab)” is inactive. Presses “\(handoff.button.value)” only in the newly \
              selected tab. The tab may remain open if verification fails.
              """
            )
            .font(.caption)
          } else if let sheet = route.sheetHandoff {
            if let delay = route.prefixHoldMilliseconds {
              Text("Hold the first key for \(delay) ms. The saved prefix can stay active for further choices.")
                .font(.caption)
            }
            Text(
              """
              Runs the menu once in \(route.scopeDescription). After success, presses only the unique \
              \(sheet.button.role.rawValue) “\(sheet.button.value)” in a new sheet attached to the same focused \
              window. A failed handoff may leave the sheet open.
              """
            )
            .font(.caption)
          } else if route.keyboardPairDigest != nil {
            let cadence = route.dispatchesRepeat == true ? "Repeats while held." : "Runs once."
            if let path = route.reopenPath {
              Text("Reopens \(path). Sends the saved key only if the same process and window remain focused.")
                .font(.caption)
            }
            if route.concurrentSelection == true {
              Text(
                """
                Reads the current single-line selection in \(route.scopeDescription) before the menu runs. Inserts it \
                once only into a different, empty search field in the same window. Never pastes or submits.
                """
              )
              .font(.caption)
            } else if let text = route.searchFieldText {
              Text(
                """
                Inserts “\(text)” only if the menu moves focus from a text editor to a different, empty search field \
                in the same window. Never pastes or submits.
                """
              )
              .font(.caption)
            }
            if let tiling = route.newWindowTiling {
              Text(
                """
                After the menu succeeds, applies \(tiling.rawValue) only if one new window has focus. This arrangement \
                can move other windows.
                """
              )
              .font(.caption)
            }
            if let mode = route.requiredModeID {
              Text("Only intercepts the shortcut while session mode \(mode) is enabled.").font(.caption)
            }
            if route.menuHoldDuration != nil, route.prefixHoldMilliseconds == nil {
              Text("Starts immediately on press, as in v3, despite the saved hold duration.").font(.caption)
            }
            if route.serialSelectionSearch == true, let delay = route.prefixHoldMilliseconds {
              Text(
                """
                Hold the first key for \(delay) ms. Tries all three menus in order in \(route.scopeDescription), \
                skipping missing items. Sends the final key once only after a successful menu focuses a different \
                search field containing the original selection in the same window.
                """
              )
              .font(.caption)
            } else if route.concurrentMenuKey == true {
              Text(
                """
                Sends the saved key once only if the menu succeeds and the same window in \(route.scopeDescription) \
                stays focused.
                """
              )
              .font(.caption)
            } else if route.concurrentMenus == true {
              Text(
                """
                Tries every menu in saved order in \(route.scopeDescription), even after a match or missing item. \
                Stops on errors or focus loss. \
                \(route.dispatchesRepeat == true ? "Checks every path again while held." : "Runs once.")
                """
              )
              .font(.caption)
            } else if route.concurrentKeys == true {
              Text(
                """
                Sends each keyboard command as complete taps in \(route.scopeDescription), with 1 ms between commands. \
                Stops on failure or focus loss. \(cadence)
                """
              )
              .font(.caption)
            } else {
              Text(
                """
                Runs the saved commands in order in \(route.scopeDescription) while the original app stays focused. \
                Stops if a step fails or does nothing. \(cadence)
                """
              )
              .font(.caption)
            }
          } else if let predicate = route.buttonPredicate {
            switch predicate {
            case let .menuDescriptionSuffix(value):
              Text(
                """
                Presses the unique menu button whose description ends with “\(value)” once in the original focused \
                window of \(route.scopeDescription).
                """
              )
              .font(.caption)
            case let .anyTitle(values):
              Text(
                """
                Presses one button in the original focused window of \(route.scopeDescription) only if exactly one \
                element matches any of these titles: \(values.joined(separator: ", ")).
                """
              )
              .font(.caption)
            }
          } else if let target = route.reviewedButton, target.role == .staticText {
            Text(
              """
              Clicks the center of the unique text “\(target.value)” once in the original focused window of \
              \(route.scopeDescription). The shortcut is consumed even if the text is missing, obscured or ambiguous.
              """
            )
            .font(.caption)
          } else if let button = route.reviewedButton {
            if route.claimsSharedPrefix == true, let first = route.keys.first {
              Text(
                """
                Consumes \(first.display) as a prefix. Unavailable mapped continuations stay blocked. Switching \
                windows cancels the press.
                """
              )
              .font(.caption)
            }
            let role = button.role == .wildcard ? "any pressable button role" : button.role.rawValue
            Text(
              """
              Presses one unique match (\(role), \(button.property.rawValue): \(button.value)) once in the original \
              focused window of \(route.scopeDescription).
              """
            )
            .font(.caption)
            if let next = route.followUpButton, let delay = button.meta.delay {
              Text(
                """
                After success, waits \(delay.formatted()) ms and presses the unique button with identifier \
                \(next.value) in that same window. Stops on focus change or failure.
                """
              )
              .font(.caption)
            }
            Text("The shortcut is consumed even if the button is missing, disabled or ambiguous.").font(.caption)
          } else if route.menuNoticeDigest != nil {
            Text(
              """
              Selects the menu item once in \(route.scopeDescription). Shows the saved literal message as a \
              Notification only on success. The script is preserved, not run or approved.
              """
            )
            .font(.caption)
          } else if let bridge = route.spaceBridge {
            switch bridge.action {
            case .nextSpace: Text("Switches to the next Space, wrapping at the end.").font(.caption)
            case .previousSpace: Text("Switches to the previous Space, wrapping at the start.").font(.caption)
            case .backSpace: Text("Returns to the last visited Space.").font(.caption)
            case let .desktop(number): Text("Switches to Desktop \(number).").font(.caption)
            case let .moveWindowToDesktop(number): Text("Moves the focused window to Desktop \(number) and follows it.")
              .font(.caption)
            default: EmptyView()
            }
            Text("Uses native navigation once per press. The saved script is preserved, not run or approved.")
              .font(.caption)
          } else if route.focusBridge != nil, let kind = route.windowFocusKind {
            Text(
              """
              \(String(localized: kind.focusLabel)) once per press in \(route.scopeDescription). Uses native window \
              focus. The saved script is preserved, not run or approved.
              """
            )
            .font(.caption)
          } else if route.sharedDismissal != nil {
            Text(
              """
              Dismisses one notification or expands a collapsed stack, only after another reviewed shortcut claims the \
              prefix in \(route.scopeDescription).
              """
            )
            .font(.caption)
            if route.dismissalBridgeDigest != nil {
              Text("Uses native dismissal. The saved script is preserved, not run or approved.").font(.caption)
            }
          } else if let tidy = route.reviewedTidy {
            Text(
              """
              Arranges visible windows once on the display focused at the last key press, using \(tidy.rules.count) \
              saved rules in order. Requires an existing prefix in \(route.scopeDescription).
              """
            )
            .font(.caption)
          } else if route.overridesFunctionPrefix == true {
            Text("Runs once on press in \(route.scopeDescription), instead of waiting for a global Fn sequence.")
              .font(.caption)
          } else if route.peeksLastApplication {
            Text(
              """
              Switches to the last application on press in \(route.scopeDescription). Hold the final key longer than \
              500 ms to return on release if the same two apps are still current.
              """
            )
            .font(.caption)
          } else if let action = route.systemAction, route.claimsSharedPrefix == true {
            let effect = action == "fillAllOpenWindows" ? "Fills all open windows" : "Minimizes all open windows"
            Text("\(effect) once, only after another reviewed shortcut claims the prefix in \(route.scopeDescription).")
              .font(.caption)
          } else if route.isStandalonePlayback || route.guardedSharedPlayback == true,
                    let keys = route.generatedKeyboardSequence?.layoutPlayback?.keys {
            let output = keys.map { ($0.modifiers.map(\.rawValue) + [$0.label]).joined(separator: " ") }
              .joined(separator: ", then ")
            let cadence = route.dispatchesRepeat == true
              ? "on press and repeat, releasing the keys on key-up"
              : "once on press"
            Text("Sends \(output) \(cadence) in \(route.scopeDescription) while the original app stays focused.")
              .font(.caption)
            if route.generatedKeyboardSequence?.meta.notification != nil {
              Text("Shows a Notification for this command.").font(.caption)
            }
            if route.guardedSharedPlayback == true, let first = route.keys.first {
              if route.playbackHoldDuration != nil {
                Text("A later saved shortcut makes this prefix immediate despite the saved hold duration.")
                  .font(.caption)
              }
              if route.keys.count == 2, route.keys.last?.signature == first.signature {
                Text("Consumes the first \(first.display) in this app. Press it again to send the saved shortcut.")
                  .font(.caption)
              } else if route.usesPlaybackEdges || route.keys.count >= 3 {
                Text("Only runs after another reviewed shortcut claims \(first.display).").font(.caption)
              } else {
                Text("Consumes \(first.display) as a prefix. Unavailable mapped continuations stay blocked.")
                  .font(.caption)
              }
            }
          } else if route.sharedMenuLeaf == true {
            let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
            if let delay = route.prefixHoldMilliseconds {
              Text(
                """
                Requires another reviewed shortcut in \(route.scopeDescription). Hold the first key for \(delay) ms \
                and keep it down through both following keys. Unlike v3, the second key does not start another hold or \
                replay either prefix. The menu action \(cadence).
                """
              )
              .font(.caption)
            } else if route.keys.count == 2, let first = route.keys.first {
              Text(
                """
                Consumes \(first.display) as a prefix in \(route.scopeDescription). Unavailable mapped continuations \
                stay blocked. The menu action \(cadence).
                """
              )
              .font(.caption)
            } else {
              Text(
                """
                Selects the menu item in \(route.scopeDescription) only after another shortcut has claimed the prefix. \
                The final key \(cadence).
                """
              )
              .font(.caption)
            }
          } else if route.menuPassthrough == true {
            let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
            Text(
              """
              Passes the key press and release through to \(route.scopeDescription). The menu action \(cadence); key \
              repeats are consumed.
              """
            )
            .font(.caption)
          } else if route.menuHoldDuration != nil {
            if let delay = route.prefixHoldMilliseconds, route.claimsSharedPrefix == true {
              let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
              Text(
                """
                Hold the first key for \(delay) ms before changing modifiers in \(route.scopeDescription). Early taps \
                replay; other saved branches stay reserved. The menu action \(cadence).
                """
              )
              .font(.caption)
            } else if let delay = route.prefixHoldMilliseconds {
              Text(
                """
                Hold the first key for \(delay) ms, then press the second key to select the menu item in \
                \(route.scopeDescription).
                """
              )
              .font(.caption)
            } else {
              let cadence = route.dispatchesRepeat == true ? "repeats while held" : "does not repeat"
              Text("Selects the menu item immediately in \(route.scopeDescription), as in v3; \(cadence).")
                .font(.caption)
            }
          } else if route.guardedIncomingPaths != nil, route.dispatchesRepeat == true {
            Text(
              """
              Selects the menu item immediately in \(route.scopeDescription) and repeats while held. Requires a \
              reviewed Control prefix.
              """
            )
            .font(.caption)
          } else {
            Text("Consumes matching key-downs in \(route.scopeDescription).")
              .font(.caption)
          }
          if let paths = route.guardedIncomingPaths {
            ForEach(paths.indices, id: \.self) { index in
              Text("Skips the standalone action during \(paths[index].map(\.display).joined(separator: " → ")).")
                .font(.caption)
            }
          }
        }
        if let route = draft.review.applicationActivation, route.workflowID == workflow.id {
          Text("Also runs when \(route.bundleIdentifier) becomes frontmost.")
            .font(.caption)
        }
        if let route = draft.review.keyboardActivations.first(where: { $0.workflowID == workflow.id }) {
          keyboardChord(route)
        }
        if let route = draft.review.keyboardSequenceActivations.first(where: { $0.workflowID == workflow.id }) {
          let chords = route.sequence.chords.map { chord in
            chordName(keyCode: chord.keyCode, modifiers: chord.modifiers.map(\.rawValue))
          }
          Text("Keyboard sequence: \(chords.joined(separator: ", then ")).").font(.caption)
          if route.sequence.heldLeader == true {
            Text("Hold the first key across matches. Tap it alone to send it normally.").font(.caption)
          } else if route.sequence.leaderKey == true {
            Text("Suppresses matched keystrokes and replays an unused prefix.").font(.caption)
          }
          if let bundle = route.sequence.bundleIdentifier {
            Text("Only when \(bundle) is frontmost.").font(.caption)
          } else if !route.excludedBundleIdentifiers.isEmpty {
            Text("Global except in: \(route.excludedBundleIdentifiers.sorted().joined(separator: ", ")).")
              .font(.caption)
          }
        }
      }
    }

    @ViewBuilder
    private func keyboardChord(_ route: ConfigurationFile.KeyboardActivation) -> some View {
      let chord = chordName(keyCode: route.chord.keyCode, modifiers: route.chord.modifiers.map(\.rawValue))
      Text("Keyboard trigger: \(chord).").font(.caption)
      if route.originalKey != nil {
        if route.chord.modifiers.contains(.command) { Text("Left modifiers only.").font(.caption) }
        Text("Original binding: consumes the press and repeats; passes the release.").font(.caption)
      } else if route.chord.consumesInput == true {
        Text("Consumes the matched keystroke.").font(.caption)
      }
      if let mode = route.chord.modeID {
        Text("Only in keyboard set \(mode).").font(.caption)
      }
      if let bundle = route.chord.bundleIdentifier {
        Text("Only when \(bundle) is frontmost.").font(.caption)
      } else if !route.excludedBundleIdentifiers.isEmpty {
        let bundles = route.excludedBundleIdentifiers.sorted().joined(separator: ", ")
        Text("Global except in: \(bundles).").font(.caption)
      } else if route.chord.isImportedWorkflowShortcut == true {
        Text("Global shortcut. The matched keystroke is passed through.").font(.caption)
      }
    }

    private func chordName(keyCode: UInt16, modifiers: [String]) -> String {
      (modifiers.map(\.capitalized) + [EditorShortcutBadge.keyName(keyCode, layout: layout)])
        .joined(separator: " + ")
    }

    private func workflowName(_ workflow: ConfigurationFile.ActivationReview.Workflow) -> some View {
      VStack(alignment: .leading) {
        Text(workflow.name)
        Text("\(workflow.configurationName) › \(workflow.groupName)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }

    private func approve() {
      saving = true
      error = nil
      Task {
        defer { saving = false }
        do {
          try await configuration.approveActivation(draft)
          dismiss()
        } catch {
          let message = error.localizedDescription
          self.error = message
          AccessibilityNotification.Announcement(message).post()
        }
      }
    }
  }
}
