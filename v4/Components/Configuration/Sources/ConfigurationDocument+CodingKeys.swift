extension ConfigurationDocument.Configuration {
  enum LegacyKeys: String, CodingKey, CaseIterable {
    case id, name, groups, userModes
  }
}

extension ConfigurationDocument.Group {
  enum LegacyKeys: String, CodingKey, CaseIterable {
    case id, name, symbol, color, disabled, workflows, rule, userModes
  }
}

extension ConfigurationDocument.Workflow {
  enum LegacyKeys: String, CodingKey, CaseIterable {
    case id, name, enabled, disabled, commands, execution, trigger, keyboardShortcuts, metadata
  }
}
