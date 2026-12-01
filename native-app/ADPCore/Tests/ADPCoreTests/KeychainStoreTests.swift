// KeychainStoreTests — the Keychain wrapper against a fake `SecItemAPI`.
//
// No real keychain is touched; password values appear only inside assertions,
// never in a print.

import XCTest
import Security
@testable import ADPCore

final class KeychainStoreTests: XCTestCase {

    // MARK: - Fake Security framework (one generic-password item)

    private final class FakeSecItem {
        /// Current item: account = login, data = UTF-8 password.
        var account: String?
        var passwordData: Data?

        var queries: [[String: Any]] = []
        var addedAttributes: [[String: Any]] = []
        var updateCallQueries: [[String: Any]] = []
        var updateCallChanges: [[String: Any]] = []
        var deleteCalls = 0

        /// Forces `SecItemCopyMatching` to fail (e.g. `errSecAuthFailed`).
        var copyStatusOverride: OSStatus?
        /// Forces `SecItemUpdate` to fail (triggers the recreate path).
        var updateStatusOverride: OSStatus?

        func api() -> SecItemAPI {
            SecItemAPI(
                copyMatching: { [unowned self] query in
                    self.queries.append(query)
                    if let status = self.copyStatusOverride {
                        return (status, nil)
                    }
                    guard let account = self.account, let data = self.passwordData else {
                        return (errSecItemNotFound, nil)
                    }
                    // Same shape rules as SecItemCopyMatching: the result follows
                    // the requested return keys.
                    let wantsAttributes = (query[kSecReturnAttributes as String] as? Bool) ?? false
                    let wantsData = (query[kSecReturnData as String] as? Bool) ?? false
                    if wantsAttributes && wantsData {
                        return (errSecSuccess, [
                            kSecAttrAccount as String: account,
                            kSecValueData as String: data,
                        ])
                    }
                    if wantsData { return (errSecSuccess, data) }
                    if wantsAttributes { return (errSecSuccess, [kSecAttrAccount as String: account]) }
                    return (errSecSuccess, nil)
                },
                add: { [unowned self] attributes in
                    self.addedAttributes.append(attributes)
                    guard let account = attributes[kSecAttrAccount as String] as? String,
                          let data = attributes[kSecValueData as String] as? Data else {
                        return errSecParam
                    }
                    if let existing = self.account, existing == account {
                        return errSecDuplicateItem
                    }
                    self.account = account
                    self.passwordData = data
                    return errSecSuccess
                },
                update: { [unowned self] query, changes in
                    self.updateCallQueries.append(query)
                    self.updateCallChanges.append(changes)
                    if let status = self.updateStatusOverride {
                        return status
                    }
                    guard let account = query[kSecAttrAccount as String] as? String,
                          account == self.account,
                          let data = changes[kSecValueData as String] as? Data else {
                        return errSecItemNotFound
                    }
                    self.passwordData = data
                    return errSecSuccess
                },
                delete: { [unowned self] query in
                    self.deleteCalls += 1
                    guard self.account != nil else { return errSecItemNotFound }
                    if let account = query[kSecAttrAccount as String] as? String,
                       account != self.account {
                        return errSecItemNotFound
                    }
                    self.account = nil
                    self.passwordData = nil
                    return errSecSuccess
                }
            )
        }
    }

    private var fake = FakeSecItem()
    private var store: KeychainStore!

    override func setUp() {
        super.setUp()
        fake = FakeSecItem()
        store = KeychainStore(api: fake.api())
    }

    override func tearDown() {
        store = nil
        fake = FakeSecItem()
        super.tearDown()
    }

    // MARK: - Login keychain targeting

    /// Every query the wrapper builds must stay inside the standard login
    /// keychain: one service-scoped, non-synchronizable item, with no access
    /// group and no data-protection flag (no entitlements needed).
    func testEveryQueryTargetsTheLoginKeychainItem() throws {
        try store.save(login: "user@example.com", password: "s3cret")
        _ = store.load()
        _ = store.hasStoredCredential()
        store.delete()

        XCTAssertFalse(fake.queries.isEmpty)
        for query in fake.queries {
            XCTAssertEqual(query[kSecAttrService as String] as? String, KeychainStore.service)
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
            XCTAssertNil(query[kSecAttrAccessGroup as String])
            XCTAssertNil(query[kSecUseDataProtectionKeychain as String])
        }
        for query in fake.updateCallQueries {
            XCTAssertEqual(query[kSecAttrService as String] as? String, KeychainStore.service)
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
            XCTAssertNil(query[kSecAttrAccessGroup as String])
            XCTAssertNil(query[kSecUseDataProtectionKeychain as String])
        }
        for attributes in fake.addedAttributes {
            XCTAssertEqual(attributes[kSecAttrService as String] as? String, KeychainStore.service)
            XCTAssertEqual(attributes[kSecAttrSynchronizable as String] as? Bool, false)
            XCTAssertNil(attributes[kSecAttrAccessGroup as String])
            XCTAssertNil(attributes[kSecUseDataProtectionKeychain as String])
        }
    }

    // MARK: - Roundtrip

    func testSaveThenLoadRoundtrip() throws {
        try store.save(login: "user@example.com", password: "s3cret!\"é")

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded, StoredCredential(login: "user@example.com", password: "s3cret!\"é"))
        XCTAssertEqual(fake.account, "user@example.com")
        XCTAssertEqual(fake.passwordData, Data("s3cret!\"é".utf8))
    }

    func testSaveStoresNonSynchronizableLoginKeychainItem() throws {
        try store.save(login: "user@example.com", password: "s3cret")

        let attributes = try XCTUnwrap(fake.addedAttributes.last)
        XCTAssertEqual(attributes[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(attributes[kSecAttrService as String] as? String, KeychainStore.service)
        XCTAssertEqual(attributes[kSecAttrAccount as String] as? String, "user@example.com")
        XCTAssertEqual(attributes[kSecAttrSynchronizable as String] as? Bool, false)
        // Zero-input design: no ACL (that would re-introduce a user prompt), no
        // iCloud sync, no protection class, no access group. The login-keychain
        // ACL is the access control.
        XCTAssertNil(attributes[kSecAttrAccessControl as String])
        XCTAssertNil(attributes[kSecAttrAccessible as String])
        XCTAssertNil(attributes[kSecAttrAccessGroup as String])
        XCTAssertNil(attributes[kSecUseDataProtectionKeychain as String])
    }

    // MARK: - Load failures

    func testLoadMissingItemReturnsNil() {
        XCTAssertNil(store.load())
        XCTAssertEqual(fake.queries.count, 1)
    }

    func testLoadCopyFailureReturnsNil() {
        fake.copyStatusOverride = errSecAuthFailed
        XCTAssertNil(store.load())
    }

    // MARK: - Existence (metadata only)

    func testHasStoredCredentialFalseWhenEmpty() {
        XCTAssertFalse(store.hasStoredCredential())
    }

    func testHasStoredCredentialTrueAfterSave() throws {
        try store.save(login: "user@example.com", password: "s3cret")
        XCTAssertTrue(store.hasStoredCredential())
    }

    func testHasStoredCredentialDoesNotRequestTheData() throws {
        try store.save(login: "user@example.com", password: "s3cret")
        XCTAssertTrue(store.hasStoredCredential())

        let query = try XCTUnwrap(fake.queries.last)
        // Metadata only: no item data, service-scoped, no account filter.
        XCTAssertEqual(query[kSecReturnData as String] as? Bool, false)
        XCTAssertEqual(query[kSecAttrService as String] as? String, KeychainStore.service)
        XCTAssertNil(query[kSecAttrAccount as String])
    }

    // MARK: - Delete

    func testDeleteRemovesItem() throws {
        try store.save(login: "user@example.com", password: "s3cret")
        store.delete()

        XCTAssertFalse(store.hasStoredCredential())
        XCTAssertNil(store.load())
        XCTAssertNil(fake.account)
    }

    func testDeleteOnMissingItemIsSilent() {
        store.delete()
        XCTAssertEqual(fake.deleteCalls, 1)
        XCTAssertFalse(store.hasStoredCredential())
    }

    /// Account-scoped delete: only the item stored under that login goes away,
    /// so re-keying a credential (manual account-id edit) cannot leave the
    /// stale login behind.
    func testDeleteLoginRemovesOnlyThatAccount() throws {
        try store.save(login: "old-login", password: "s3cret")

        store.delete(login: "other-login")
        XCTAssertEqual(fake.account, "old-login")
        XCTAssertTrue(store.hasStoredCredential())

        store.delete(login: "old-login")
        XCTAssertNil(fake.account)
        XCTAssertFalse(store.hasStoredCredential())
    }

    // MARK: - Overwrite

    func testSaveOverwritesExistingItemViaUpdate() throws {
        try store.save(login: "user@example.com", password: "old")
        try store.save(login: "user@example.com", password: "new")

        XCTAssertEqual(fake.updateCallQueries.count, 1)
        XCTAssertEqual(fake.addedAttributes.count, 2)
        // The update touches the value only.
        let changes = try XCTUnwrap(fake.updateCallChanges.last)
        XCTAssertNotNil(changes[kSecValueData as String])
        XCTAssertNil(changes[kSecAttrAccessControl as String])
        XCTAssertNil(changes[kSecAttrAccessible as String])
        XCTAssertNil(changes[kSecAttrAccessGroup as String])
        XCTAssertEqual(try XCTUnwrap(store.load()).password, "new")
    }

    func testSaveRecreatesItemWhenUpdateFails() throws {
        try store.save(login: "user@example.com", password: "old")
        fake.updateStatusOverride = errSecParam
        try store.save(login: "user@example.com", password: "new")

        XCTAssertEqual(fake.updateCallQueries.count, 1)
        XCTAssertEqual(fake.deleteCalls, 1)
        // add (initial) + add (duplicate) + add (recreate)
        XCTAssertEqual(fake.addedAttributes.count, 3)
        XCTAssertEqual(try XCTUnwrap(store.load()).password, "new")
    }

    func testSaveThrowsOnUnhandledStatus() {
        let failing = SecItemAPI(
            copyMatching: { _ in (errSecItemNotFound, nil) },
            add: { _ in errSecInteractionNotAllowed },
            update: { _, _ in errSecParam },
            delete: { _ in errSecSuccess }
        )
        let failingStore = KeychainStore(api: failing)

        XCTAssertThrowsError(try failingStore.save(login: "user@example.com", password: "s3cret")) { error in
            XCTAssertEqual(error as? KeychainError, .osStatus(errSecInteractionNotAllowed))
        }
    }
}
