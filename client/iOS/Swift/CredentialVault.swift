/*
 Saved RDP credentials, protected by the iOS keychain and Face ID / Touch ID.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import Foundation
import LocalAuthentication
import Security

/// Localized string (the Chinese text is the key; see en.lproj/Localizable.strings).
func L(_ key: String) -> String {
	NSLocalizedString(key, comment: "")
}

/// Stores username / password / domain per server in the keychain.
/// Items require user presence (Face ID, Touch ID or the device passcode) to be read
/// and never leave this device (no iCloud keychain sync, not in backups).
@objc(RDPCredentialVault)
final class CredentialVault: NSObject {
	private static let service = "com.freerdp.ifreerdp.saved-credentials"

	/// Key of the credentials handed to the last connection attempt, so that they can be
	/// dropped again if the server rejects them.
	@objc static var lastUsedKey: String?

	// MARK: - Queries

	@objc(hasCredentialsForKey:)
	static func hasCredentials(forKey key: String) -> Bool {
		let context = LAContext()
		context.interactionNotAllowed = true
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: key,
			kSecMatchLimit as String: kSecMatchLimitOne,
			kSecReturnAttributes as String: true,
			kSecUseAuthenticationContext as String: context,
		]
		let status = SecItemCopyMatching(query as CFDictionary, nil)
		return status == errSecSuccess || status == errSecInteractionNotAllowed
	}

	/// Keys of all saved credentials (reading the list needs no authentication).
	@objc static func allKeys() -> [String] {
		let context = LAContext()
		context.interactionNotAllowed = true
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecMatchLimit as String: kSecMatchLimitAll,
			kSecReturnAttributes as String: true,
			kSecUseAuthenticationContext as String: context,
		]
		var items: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
		      let list = items as? [[String: Any]]
		else { return [] }
		return list.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
	}

	/// Human readable name of the authentication method the device will use.
	@objc static var biometryName: String {
		let context = LAContext()
		var error: NSError?
		guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
			return L("裝置密碼")
		}
		switch context.biometryType {
		case .faceID: return "Face ID"
		case .touchID: return "Touch ID"
		default:
			if #available(iOS 17.0, *), context.biometryType == .opticID {
				return "Optic ID"
			}
			return L("裝置密碼")
		}
	}

	/// Whether credentials can be protected at all (a device passcode must be set).
	@objc static var isAvailable: Bool {
		LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
	}

	// MARK: - Save / delete

	@discardableResult
	@objc(saveUsername:password:domain:forKey:)
	static func save(username: String, password: String, domain: String, forKey key: String) -> Bool {
		delete(forKey: key)

		var cfError: Unmanaged<CFError>?
		guard let access = SecAccessControlCreateWithFlags(
			nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, &cfError)
		else {
			cfError?.release()
			return false
		}

		let payload = ["username": username, "password": password, "domain": domain]
		guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }

		let item: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: key,
			kSecAttrLabel as String: "iFreeRDP: \(key)",
			kSecAttrAccessControl as String: access,
			kSecValueData as String: data,
		]
		return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
	}

	@objc(deleteCredentialsForKey:)
	static func delete(forKey key: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: key,
		]
		SecItemDelete(query as CFDictionary)
	}

	/// Drop the credentials used by the last attempt (called when the server rejected them).
	@objc static func forgetLastUsed() {
		if let key = lastUsedKey {
			delete(forKey: key)
		}
		lastUsedKey = nil
	}

	// MARK: - Load

	/// Asks for Face ID / Touch ID (falling back to the passcode) and returns a dictionary
	/// with "username", "password" and "domain", or nil if cancelled / not found.
	/// The completion handler is always called on the main thread.
	@objc(loadCredentialsForKey:reason:completion:)
	static func load(forKey key: String, reason: String,
	                 completion: @escaping (NSDictionary?) -> Void) {
		let context = LAContext()
		context.localizedFallbackTitle = L("輸入密碼")
		context.localizedCancelTitle = L("手動輸入")

		context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
			var result: NSDictionary?
			if success {
				let query: [String: Any] = [
					kSecClass as String: kSecClassGenericPassword,
					kSecAttrService as String: service,
					kSecAttrAccount as String: key,
					kSecMatchLimit as String: kSecMatchLimitOne,
					kSecReturnData as String: true,
					kSecUseAuthenticationContext as String: context,
				]
				var item: CFTypeRef?
				if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
				   let data = item as? Data,
				   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
					result = dict as NSDictionary
				}
			}
			DispatchQueue.main.async { completion(result) }
		}
	}
}
