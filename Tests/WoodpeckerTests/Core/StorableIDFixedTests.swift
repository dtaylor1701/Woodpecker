import Foundation
import Testing
import Woodpecker

@Suite("StorableID.fixed")
struct StorableIDFixedTests {
  @Test("Is stored, with a UUID that is all zeros except its last byte")
  func value() {
    let id = StorableID.fixed(0x2A)
    #expect(id.stored)
    #expect(id.value == UUID(uuidString: "00000000-0000-0000-0000-00000000002A"))
  }

  @Test("The same suffix gives equal IDs, and different suffixes different ones")
  func identity() {
    #expect(StorableID.fixed(7) == StorableID.fixed(7))
    #expect(StorableID.fixed(7) != StorableID.fixed(8))
  }
}
