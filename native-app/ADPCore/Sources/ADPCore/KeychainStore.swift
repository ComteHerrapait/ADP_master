// KeychainStore.swift — the app's own Keychain item holding the ADP login/password
// used to auto-fill the real ADP sign-in form (never a re-implemented API login).
//
// Zero-input vault — no biometric prompt, no LocalAuthentication:
//   • The item is a DATA-PROTECTION keychain item (`kSecUseDataProtectionKeychain`)
//     bound to the app's signed access group
//     `Y5M72SD82P.com.legallais.adpmaster` (`kSecAttrAccessGroup`). macOS then
//     denies every other process: reading it needs a binary signed with that
//     group (the group comes from the embedded provisioning profile, see
//     Xcode automatic signing), which is the access control — not a user prompt.
//   • The item is device-only (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`,
//     not iCloud-synced) and there is NO `kSecAttrAccessControl` on it: an ACL
//     item would need the biometric prompt this design deliberately dropped.
//   • `keychain-access-groups` / `application-identifier` are RESTRICTED
//     entitlements: claiming them without an embedded provisioning profile makes
//     AMFI kill the process, and `SecItemAdd` then fails -34018. Xcode automatic
//     signing creates, renews and embeds that profile (team `Y5M72SD82P`).
//   • The password is never logged, printed or written anywhere but this item.
//     Diagnostics only ever carry the OSStatus.
//   • The login is the item's account, so a different login naturally becomes a
//     second item; `hasStoredCredential` is a metadata-only existence check.
//
// The Security framework is reached through `SecItemAPI`, an injectable seam, so
// the whole file is unit-tested against a fake: `swift test` never touches the
// real keychain.

import Foundation
import Security

/// One saved ADP login/password pair.
///
/// Deliberately not `Codable`: it must never be serialised to disk or into the
/// widget snapshot.
public struct StoredCredential: Equatable {
    public let login: String
    public let password: String

    public init(login: String, password: String) {
        self.login = login
        self.password = password
    }
}

/// Failure modes of `KeychainStore.save`. No case ever carries item contents.
public enum KeychainError: Error, Equatable {
    /// The Security framework refused the operation (`OSStatus` only).
    case osStatus(OSStatus)
    /// The password could not be encoded as UTF-8.
    case encodingFailed
}

/// Injectable seam over the four `SecItem*` calls.
///
/// Every field defaults to the real implementation (`SecItemAPI.live`); tests
/// substitute a fake so no real keychain is involved. `copyMatching` mirrors
/// `SecItemCopyMatching`'s query + out-parameter shape by returning the status and
/// the bridged result object (a `Data` or a `[String: Any]`, depending on the
/// requested return keys).
public struct SecItemAPI {
    public var copyMatching: ([String: Any]) -> (status: OSStatus, result: Any?)
    public var add: ([String: Any]) -> OSStatus
    public var update: ([String: Any], [String: Any]) -> OSStatus
    public var delete: ([String: Any]) -> OSStatus

    public init(
        copyMatching: @escaping ([String: Any]) -> (status: OSStatus, result: Any?),
        add: @escaping ([String: Any]) -> OSStatus,
        update: @escaping ([String: Any], [String: Any]) -> OSStatus,
        delete: @escaping ([String: Any]) -> OSStatus
    ) {
        self.copyMatching = copyMatching
        self.add = add
        self.update = update
        self.delete = delete
    }

    /// The real Security framework.
    public static let live = SecItemAPI(
        copyMatching: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        },
        add: { attributes in
            SecItemAdd(attributes as CFDictionary, nil)
        },
        update: { query, attributes in
            SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        },
        delete: { query in
            SecItemDelete(query as CFDictionary)
        }
    )
}

/// Single generic-password item: service `ADPMaster.ADP`, account = the ADP login.
public final class KeychainStore {

    /// The app's own service name — never ADP's.
    public static let service = "ADPMaster.ADP"

    /// The signed access group the item belongs to; the `Y5M72SD82P` prefix is the
    /// team ID, and the group itself comes from the embedded provisioning profile.
    /// macOS only lets a binary carrying this group in its entitlements read the
    /// item.
    public static let accessGroup = "Y5M72SD82P.com.legallais.adpmaster"

    private let api: SecItemAPI

    public init(api: SecItemAPI = .live) {
        self.api = api
    }

    // MARK: - Queries

    /// Class + service + vault binding, so every operation targets the one
    /// app-owned item inside the app's own data-protection keychain group.
    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainStore.service,
            kSecAttrAccessGroup as String: KeychainStore.accessGroup,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private func accountQuery(_ login: String) -> [String: Any] {
        var query = baseQuery
        query[kSecAttrAccount as String] = login
        return query
    }

    // MARK: - Existence (metadata only)

    /// True when a credential is stored. Metadata-only query: no item data is
    /// requested, so the read costs nothing beyond the access-group check.
    public func hasStoredCredential() -> Bool {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        let (status, _) = api.copyMatching(query)
        return status == errSecSuccess
    }

    // MARK: - Load

    /// Reads the stored pair. No user interaction: the access-group entitlement
    /// is what grants the read. Returns nil on any failure and only logs statuses.
    public func load() -> StoredCredential? {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true

        let (status, result) = api.copyMatching(query)
        switch status {
        case errSecSuccess:
            break
        case errSecItemNotFound:
            return nil
        default:
            logKeychain("[keychain] load → OSStatus \(status)")
            return nil
        }

        guard let item = result as? [String: Any],
              let login = item[kSecAttrAccount as String] as? String,
              let data = item[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8)
        else {
            logKeychain("[keychain] load → unexpected item shape")
            return nil
        }
        return StoredCredential(login: login, password: password)
    }

    // MARK: - Save (upsert)

    /// Creates the item, or overwrites the existing one for the same login.
    public func save(login: String, password: String) throws {
        guard let data = password.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        // Zero-input item: device-only, never iCloud-synced, no ACL. The access
        // group travels in `baseQuery` (see the header).
        var attributes = accountQuery(login)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false

        let addStatus = api.add(attributes)
        if addStatus == errSecSuccess { return }

        guard addStatus == errSecDuplicateItem else {
            logKeychain("[keychain] save → OSStatus \(addStatus)")
            throw KeychainError.osStatus(addStatus)
        }

        // Upsert: only the stale value (and its protection class) changes.
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        let query = accountQuery(login)
        let updateStatus = api.update(query, changes)
        if updateStatus == errSecSuccess { return }

        // Fall back to recreating the item, so no stale value can survive.
        logKeychain("[keychain] update → OSStatus \(updateStatus), recreating the item")
        _ = api.delete(query)
        let recreateStatus = api.add(attributes)
        guard recreateStatus == errSecSuccess else {
            logKeychain("[keychain] save → OSStatus \(recreateStatus)")
            throw KeychainError.osStatus(recreateStatus)
        }
    }

    // MARK: - Delete

    /// Removes the item. A missing item is a silent success.
    public func delete() {
        let status = api.delete(baseQuery)
        if status != errSecSuccess && status != errSecItemNotFound {
            logKeychain("[keychain] delete → OSStatus \(status)")
        }
    }
}

// MARK: - Diagnostics (status only, never values)

private func logKeychain(_ line: String) {
    print(line)
    fflush(stdout)
}
