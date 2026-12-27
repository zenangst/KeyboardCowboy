import SwiftUI

struct MigrationPermissionRow: View {
  let row: MigrationReviewPresentation.Row

  var body: some View {
    VStack(alignment: .leading, spacing: \.labelGap) {
      VStack(alignment: .leading, spacing: \.labelGap) {
        Text(verbatim: row.name).font(.subheadline.bold())
        Text(verbatim: row.location).foregroundStyle(.secondary)
        Text(status).bold()
        Text(reason)
        if let matches = row.projectedReceiptMatches {
          Text(matches
            ? "An existing receipt matches the projected review. This does not establish effective permission."
            : "No existing receipt matches the projected review.")
            .foregroundStyle(.secondary)
        }
        Text(row.isIncluded ? "Included for review only" : "Excluded from migration permission review")
          .foregroundStyle(.secondary)
        if row.requiresActivationProjection {
          Text("This review resolves in the activation projection only. The pending copy stays inactive.")
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityElement(children: .combine)
      DisclosureGroup("Review details for \(row.name)") {
        VStack(alignment: .leading, spacing: \.labelGap) {
          Text(verbatim: address).font(.caption.monospaced())
          evidence("Original permission", details: row.before)
          if let after = row.after {
            evidence("Projected behavior after activation", details: after)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
      }
    }
  }

  private var status: LocalizedStringKey {
    switch row.classification {
    case .equivalent: "Behavior preserved"
    case .changed: "Behavior or authority changed"
    case .unavailable: "Unavailable"
    }
  }

  private var reason: LocalizedStringKey {
    switch row.classification {
    case .equivalent: "The projected behavior matches the original."
    case .changed: "The projected behavior differs from the original. It needs a separate command review."
    case .unavailable(.noProjectedReview): "No supported permission review resolves in the projected upgrade."
    case .unavailable(.unprovenBehavior): "There isn’t enough evidence to verify equivalent behavior."
    }
  }

  private var address: String {
    let workflow = row.id.workflow
    return """
    \(row.id.location.path)
    Configuration: \(workflow.configurationID)
    Group: \(workflow.groupID)
    Workflow: \(workflow.workflowID)
    Command: \(row.id.commandID)
    """
  }

  @ViewBuilder private func evidence(_ title: LocalizedStringKey, details: [String]) -> some View {
    Text(title).bold().accessibilityHeading(.h3)
    ForEach(details, id: \.self) { detail in
      Text(verbatim: detail).font(.caption.monospaced())
    }
  }
}
