import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ConfigurationsMenu: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var isPresented = false

    var content: some View {
      VStack {
        Button {
          isPresented.toggle()
        } label: {
          HStack {
            Text(title)
            Spacer()
            Image(systemName: "chevron.up.chevron.down")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, \.large)
          .padding(.vertical, \.small)
          .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(.quaternary.opacity(0.35))
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(configuration.configurations.isEmpty)
        .frame(maxWidth: .infinity, alignment: .leading)
        .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
          VStack(spacing: \.small) {
            ForEach(configuration.configurations, content: configurationOption)
          }
          .padding()
          .frame(width: 220)
        }
        if let error = configuration.reloadError {
          Text(error)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if configuration.canImportLegacy {
          ImportLegacyConfiguration()
        }
        ActivationReviewButton()
      }
    }

    private var title: String {
      switch configuration.state {
      case .loading: "Loading configurations…"
      case .empty: "No configurations"
      case let .failed(message): message
      case .loaded: configuration.selectedConfiguration?.name ?? "Select a configuration"
      }
    }

    private func configurationOption(_ option: ConfigurationDocument.Configuration) -> some View {
      Button {
        configuration.selectConfiguration(option.id)
        isPresented = false
      } label: {
        HStack {
          Text(option.name)
          Spacer()
          if configuration.selectedConfigurationID == option.id {
            Image(systemName: "checkmark")
              .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, \.large)
        .padding(.vertical, \.small)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
