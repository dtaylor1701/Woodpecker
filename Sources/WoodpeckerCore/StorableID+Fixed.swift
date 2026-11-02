import Foundation

extension StorableID {
  /// A stored ID whose UUID is all zeros except for its last byte, for deterministic test and preview fixtures:
  /// snapshot renders and test data get the same identifiers on every run.
  ///
  /// Different suffixes give different IDs; the same suffix always gives an equal one. Don't use it for real models.
  public static func fixed(_ suffix: UInt8) -> StorableID {
    .stored(UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, suffix)))
  }
}
