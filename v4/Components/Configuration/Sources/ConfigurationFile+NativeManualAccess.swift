extension ConfigurationFile {
  mutating func preserveManualAccess(from stored: Self) {
    let converted = self
    for c in configurations.indices {
      for g in configurations[c].groups.indices {
        for w in configurations[c].groups[g].workflows.indices {
          let old = stored.configurations[c].groups[g].workflows[w]
          let new = converted.configurations[c].groups[g].workflows[w]
          // Conversion of stored commands must not authorize a new ordinary run.
          guard case .unsupported = stored.executionSupport(for: old),
                case let .steps(steps) = converted.executionSupport(for: new), !steps.isEmpty else { continue }

          configurations[c].groups[g].workflows[w].preventsManualExecution = true
        }
      }
    }
  }
}
