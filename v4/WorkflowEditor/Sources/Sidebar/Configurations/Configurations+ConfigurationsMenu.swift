import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ConfigurationsMenu: View {
    private enum FocusTarget: Hashable {
      case configuration, activationReview
    }

    @Environment(EditorConfiguration.self) private var configuration
    @State private var isPresented = false
    @State private var activationDraft: EditorConfiguration.ActivationDraft?
    @FocusState private var keyboardFocus: FocusTarget?
    @AccessibilityFocusState(for: .voiceOver) private var voiceOverFocus: FocusTarget?

    var content: some View {
      VStack {
        if configuration.configurations.isEmpty {
          configurationLabel
            .accessibilityElement(children: .combine)
            .focusable()
            .focused($keyboardFocus, equals: .configuration)
            .accessibilityFocused($voiceOverFocus, equals: .configuration)
        } else {
          Button {
            isPresented.toggle()
          } label: {
            configurationLabel
          }
          .buttonStyle(.plain)
          .focused($keyboardFocus, equals: .configuration)
          .accessibilityFocused($voiceOverFocus, equals: .configuration)
          .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(spacing: \.small) {
              ForEach(configuration.configurations) { option in
                ConfigurationOption(
                  option: option, selected: configuration.selectedConfigurationID == option.id,
                ) {
                  configuration.selectConfiguration(option.id)
                  isPresented = false
                }
              }
            }
            .padding()
            .frame(width: 220)
          }
        }
        if let error = configuration.reloadError {
          Text(error)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let notice = configuration.saveApprovalNotice {
          Label(notice, systemImage: "exclamationmark.triangle")
            .font(.caption)
        }
        if configuration.canImportLegacy {
          ImportLegacyConfiguration()
        }
        if configuration.canReviewActivation {
          Button("Review Activation…") { activationDraft = configuration.activationDraft() }
            .focused($keyboardFocus, equals: .activationReview)
            .accessibilityFocused($voiceOverFocus, equals: .activationReview)
        }
      }
      .sheet(item: $activationDraft, onDismiss: restoreActivationReviewFocus) { draft in
        ActivationReviewSheet(draft: draft)
      }
    }

    private var configurationLabel: some View {
      HStack {
        Text(title)
        Spacer()
        if !configuration.configurations.isEmpty {
          Image(systemName: "chevron.up.chevron.down")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, \.large)
      .padding(.vertical, \.small)
      .background {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(.quaternary.opacity(0.35))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func restoreActivationReviewFocus() {
      let target: FocusTarget = configuration.canReviewActivation ? .activationReview : .configuration
      keyboardFocus = target
      voiceOverFocus = target
    }

    private var title: String {
      switch configuration.state {
      case .loading: "Loading configurations…"
      case .empty: "No configurations"
      case let .failed(message): message
      case .loaded: configuration.selectedConfiguration?.name ?? "Select a configuration"
      }
    }
  }
}
