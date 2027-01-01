import Bonzai
import Configuration
import SwiftUI

extension DetailSplit {
  struct WorkflowToolbar: ViewModifier {
    @Environment(\.brand) private var brand
    @Environment(EditorConfiguration.self) private var configuration
    @Spacing private var spacing
    @State private var detailWidth: CGFloat = 0
    @Binding var rename: EditorConfiguration.RenameDraft?
    let groupTint: Color?
    @ViewBuilder let search: () -> WorkflowSearchField

    func body(content: Content) -> some View {
      if #available(macOS 26, *) {
        content.overlay(alignment: .top) {
          DetailTitlebarAccessory {
            row.padding(.horizontal, \.large)
              .environment(configuration)
              .environment(\.brand, brand)
              .buttonStyle(EditorButtonStyle())
          }
          .frame(height: 0)
          .allowsHitTesting(false)
        }
      } else {
        legacyToolbar(content)
      }
    }

    private func legacyToolbar(_ content: Content) -> some View {
      let contentWidth = detailWidth - 2 * spacing.large
      return content
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { detailWidth = $0 })
        .toolbar {
          ToolbarItem {
            row.frame(width: contentWidth > 0 ? contentWidth : nil)
              .padding(.horizontal, \.small)
          }
          .hideSharedBackground()
        }
    }

    private var row: some View {
      HStack(spacing: \.large) {
        if let workflow = configuration.selectedWorkflow {
          heading(for: workflow)
        }
        Spacer(minLength: 0)
        controls
      }
    }

    private func heading(for workflow: ConfigurationDocument.Workflow) -> some View {
      HStack(spacing: \.large) {
        WorkflowIconStack(commands: workflow.commands)
        Text(workflow.name)
          .font(.headline)
          .lineLimit(1)
          .help(workflow.name)
          .onTapGesture { rename = configuration.renameDraft() }
        if configuration.canRenameWorkflow {
          WorkflowActions(rename: $rename)
        }
      }
    }

    private var controls: some View {
      HStack(spacing: \.large) {
        search()
        if configuration.selectedWorkflow != nil {
          EnableButton()
            .id(configuration.workflowAddress)
            .labelsHidden()
            .tint(groupTint)
        }
      }
    }
  }
}
