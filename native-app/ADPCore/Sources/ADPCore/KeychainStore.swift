// KeychainStore.swift — the app's own Keychain item holding the ADP login/password
// used to auto-fill the real ADP sign-in form (never a re-implemented API login).
//
// Zero-input vault — no biometric prompt, no LocalAuthentication:
//   • One generic-password item, service `ADPMaster.ADP`, account = the ADP
//     login. It lives in the STANDARD macOS login keychain: no
//     `kSecUseDataProtectionKeychain`, no `kSecAttrAccessGroup`, no entitlements.
//     This deliberately avoids the restricted `keychain-access-groups`
//     entitlement and the 7-day provisioning profile it would require, so the
//     app can be ad-hoc signed.
//   • No `kSecAttrAccessControl` and no LocalAuthentication: the macOS Login
//     Keychain ACL is the access control. The creating app gets access; after a
//     rebuild the ad-hoc signature changes, so macOS may show the standard
//     "Always Allow" keychain prompt once.
//   • The item is marked `kSecAttrSynchronizable = false`, so it is never
//     iCloud-synced. Legacy login-keychain items have no `kSecAttrAccessible`
//     protection class, so none is set.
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
/// Deliberately not `Codable`: it must never be serialised to disk or to any
/// snapshot.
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

    private let api: SecItemAPI

    public init(api: SecItemAPI = .live) {
        self.api = api
    }

    // MARK: - Queries

    /// Class + service + non-sync flag, so every operation targets the one
    /// app-owned item in the standard login keychain.
    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainStore.service,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private func accountQuery(_ login: String) -> [String: Any] {
        var query = baseQuery
        query[kSecAttrAccount as String] = login
        return query
    }

    // MARK: - Existence (metadata only)

    /// True when a credential is stored. Metadata-only query: no item data is
    /// requested, so nothing beyond the keychain ACL check happens.
    public func hasStoredCredential() -> Bool {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        let (status, _) = api.copyMatching(query)
        return status == errSecSuccess
    }

    // MARK: - Load

    /// Reads the stored pair. No biometric prompt: the login-keychain ACL is what
    /// grants the read (macOS may ask once to "Always Allow" this build).
    /// Returns nil on any failure and only logs statuses.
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

        // Zero-input item: never iCloud-synced, no ACL, no protection class
        // (legacy login-keychain items do not carry one).
        var attributes = accountQuery(login)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrSynchronizable as String] = false

        let addStatus = api.add(attributes)
        if addStatus == errSecSuccess { return }

        guard addStatus == errSecDuplicateItem else {
            logKeychain("[keychain] save → OSStatus \(addStatus)")
            throw KeychainError.osStatus(addStatus)
        }

        // Upsert: only the stale value changes.
        let changes: [String: Any] = [
            kSecValueData as String: data,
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

    /// Removes the item stored under one login only. Needed when the login
    /// changes (the account *is* the login), so the stale item cannot win a
    /// later lookup. A missing item is a silent success.
    public func delete(login: String) {
        let status = api.delete(accountQuery(login))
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
