import Configuration
import Foundation
import ServiceIPC

extension EditorConfiguration {
  func importLegacy(
    _ preview: ConfigurationWriter.LegacyImport,
    readerStatus: @escaping @Sendable () throws -> ServiceIPC.Status? = {
      try EditorConfiguration.triggerOnlyImportStatus(at: .local(allowOverride: false))
    },
  ) async throws -> URL {
    guard canImportLegacy, let location else { throw ConfigurationWriter.SaveError.readOnlyLocation }
    guard !hasUserSnapshot else { throw ConfigurationWriter.SaveError.importDestinationExists }

    let result = try await ConfigurationWriter.importNative(preview, at: location) {
      guard Self.acceptsFreshImport(try? readerStatus(), at: $0)
      else { throw ConfigurationWriter.SaveError.importReaderUnavailable }
    }
    acceptSave(result.document)
    return result.recovery
  }

  nonisolated static func triggerOnlyImportStatus(at endpoint: ServiceIPC.Endpoint) throws -> ServiceIPC.Status? {
    let reply = try ServiceIPC.status(at: endpoint)
    if let error = reply.error { throw error }

    return reply.status
  }

  @concurrent static func canPublishFreshImport(at location: ConfigurationLocation) async -> Bool {
    acceptsFreshImport(try? triggerOnlyImportStatus(at: .local(allowOverride: false)), at: location)
  }

  private nonisolated static func acceptsFreshImport(
    _ status: ServiceIPC.Status?, at location: ConfigurationLocation,
  ) -> Bool {
    guard location.isDefault, let status, status.configuration == .missing, !status.hasSnapshot else { return false }

    return status.triggerOnlyImportLocationDigest == location.snapshotDigest(for: Data())
  }
}
