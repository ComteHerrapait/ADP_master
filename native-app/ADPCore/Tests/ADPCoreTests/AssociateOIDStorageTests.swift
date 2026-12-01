// AssociateOIDStorageTests — persistence of the account id (`associateoid`).
//
// No network: `associateOID()` short-circuits on a stored value, so only the
// storage helpers are exercised. UserDefaults is injected with a throw-away
// suite so the test never touches the app's real preferences.

import XCTest
@testable import ADPCore

final class AssociateOIDStorageTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var client: AdpClient!

    override func setUp() {
        super.setUp()
        suiteName = "ADPCoreTests.associateOID.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        client = AdpClient(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        client = nil
        super.tearDown()
    }

    // MARK: - Empty state

    func testStoredIsEmptyByDefault() {
        XCTAssertEqual(client.storedAssociateOID(), "")
        XCTAssertNil(defaults.object(forKey: AdpClient.associateOIDDefaultsKey))
    }

    // MARK: - Set

    func testSetPersistsUnderTheClientKey() {
        XCTAssertEqual(client.setAssociateOID("abc123"), "abc123")
        XCTAssertEqual(client.storedAssociateOID(), "abc123")
        XCTAssertEqual(defaults.string(forKey: AdpClient.associateOIDDefaultsKey), "abc123")
    }

    func testSetTrimsSurroundingWhitespace() {
        XCTAssertEqual(client.setAssociateOID("  abc123 \n\t"), "abc123")
        XCTAssertEqual(client.storedAssociateOID(), "abc123")
    }

    func testSetOverwritesThePreviousValue() {
        client.setAssociateOID("first")
        client.setAssociateOID("second")
        XCTAssertEqual(client.storedAssociateOID(), "second")
    }

    // MARK: - Clear

    func testSetEmptyClears() {
        client.setAssociateOID("abc123")
        XCTAssertEqual(client.setAssociateOID("   "), "")
        XCTAssertEqual(client.storedAssociateOID(), "")
        XCTAssertNil(defaults.object(forKey: AdpClient.associateOIDDefaultsKey))
    }

    func testClearIsIdempotent() {
        client.setAssociateOID("abc123")
        client.clearAssociateOID()
        client.clearAssociateOID()
        XCTAssertEqual(client.storedAssociateOID(), "")
        XCTAssertNil(defaults.object(forKey: AdpClient.associateOIDDefaultsKey))
    }

    // MARK: - Round trip

    /// A fresh client on the same suite sees the stored id, and `associateOID()`
    /// returns it without hitting `/self` (the resolver short-circuits).
    func testRoundTripAcrossClients() async {
        client.setAssociateOID("abc123")

        let other = AdpClient(defaults: defaults)
        XCTAssertEqual(other.storedAssociateOID(), "abc123")
        let resolved = await other.associateOID()
        XCTAssertEqual(resolved, "abc123")
    }

    /// The manual value is what the resolver returns, so `/self` can never
    /// overwrite it.
    func testManualValueWinsOverLookup() async {
        client.setAssociateOID("typed-by-hand")
        let resolved = await client.associateOID()
        XCTAssertEqual(resolved, "typed-by-hand")
        XCTAssertEqual(client.storedAssociateOID(), "typed-by-hand")
    }
}
