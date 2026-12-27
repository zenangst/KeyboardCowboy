import Accessibility
import Configuration
import SwiftUI

struct MigrationReviewSheet: View {
  @Environment(EditorConfiguration.self) private var configuration
  @Environment(\.dismiss) private var dismiss
  @FocusState private var closeFocused: Bool
  @State private var phase = Phase.loading
  @State private var invalidated = false

  let request: MigrationReviewRequest

  private enum Phase {
    case loading
    case failed
    case loaded(MigrationReviewPresentation)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: \.sectionGap) {
      Text("Migration Review")
        .font(.headline)
        .accessibilityHeading(.h1)
      Text("Preview of a pending native upgrade. This review saves nothing, activates nothing, and grants no access.")
        .fixedSize(horizontal: false, vertical: true)
      review
      HStack {
        Spacer()
        Button("Close", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .focused($closeFocused)
      }
    }
    .padding(\.sheetInset)
    .frame(width: 600)
    .defaultFocus($closeFocused, true)
    .onChange(of: request.matches(configuration)) { _, matches in
      if !matches { invalidate() }
    }
    .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
      invalidate()
    }
    .task(id: invalidated) {
      if !invalidated { await load() }
    }
  }

  @ViewBuilder private var review: some View {
    if invalidated || !request.matches(configuration) {
      Text("The configuration, keyboard layout, permissions or a script changed. Close and reopen to review again.")
    } else {
      switch phase {
      case .loading:
        ProgressView("Preparing migration preview…")
      case .failed:
        Text("The migration preview couldn’t be prepared. No changes were made.")
      case let .loaded(presentation):
        MigrationReviewDetails(presentation: presentation)
      }
    }
  }

  private func load() async {
    guard request.matches(configuration) else { return }

    do {
      let observers = try await request.observeChanges()
      try await withThrowingTaskGroup(of: MigrationReviewRequest.Prepared?.self) { group in
        defer { group.cancelAll() }
        group.addTask { try await request.prepare() }
        group.addTask {
          await MigrationReviewRequest.waitForChange(observers)
          return nil
        }
        while let event = try await group.next() {
          guard !Task.isCancelled, !invalidated else { return }
          guard let prepared = event, request.matches(configuration) else {
            invalidate()
            return
          }

          if !prepared.observers.isEmpty {
            group.addTask { [observers = prepared.observers] in
              await MigrationReviewRequest.waitForChange(observers)
              return nil
            }
          }
          phase = .loaded(prepared.presentation)
          AccessibilityNotification.Announcement("Migration preview ready.").post()
        }
      }
    } catch MigrationPermissionPreview.Failure.conflict {
      if !Task.isCancelled { invalidate() }
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled, !invalidated else { return }

      phase = .failed
      AccessibilityNotification.Announcement("The migration preview couldn’t be prepared.").post()
    }
  }

  private func invalidate() {
    guard !invalidated else { return }

    invalidated = true
    phase = .loading
    AccessibilityNotification.Announcement("Migration preview is out of date.").post()
  }
}
