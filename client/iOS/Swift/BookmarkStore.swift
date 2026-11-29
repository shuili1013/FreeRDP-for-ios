/*
 Saved connections, quick-connect history and running sessions for the SwiftUI interface.
 Uses the same data files as the classic bookmark list, so existing bookmarks are kept.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import Combine
import Foundation
import UIKit

final class BookmarkStore: ObservableObject {
	static let shared = BookmarkStore()

	@Published private(set) var bookmarks: [ComputerBookmark] = []
	@Published private(set) var history: [String] = []
	@Published private(set) var sessions: [NSObject] = []

	/// A quick-connect bookmark whose session just ended; offer to save it.
	@Published var pendingSaveBookmark: ComputerBookmark?
	/// Set when a connection attempt failed.
	@Published var failureMessage: String?
	/// Whether the connections list is the visible screen (alerts wait until it is).
	@Published var isListVisible = false
	/// Bumped whenever saved credentials change so rows re-read the keychain.
	@Published var credentialsRevision = 0

	weak var navigationController: UINavigationController?
	private var observers: [NSObjectProtocol] = []

	private init() {
		bookmarks = Self.readArray(from: Self.bookmarksURL) as? [ComputerBookmark] ?? []
		history = Self.readArray(from: Self.historyURL) as? [String] ?? []

		let center = NotificationCenter.default
		observers.append(center.addObserver(
			forName: Notification.Name(RDPAppBridge.sessionDidDisconnectNotificationName()),
			object: nil, queue: .main
		) { [weak self] note in
			self?.sessionEnded(note.object as? NSObject, failed: false)
		})
		observers.append(center.addObserver(
			forName: Notification.Name(RDPAppBridge.sessionDidFailToConnectNotificationName()),
			object: nil, queue: .main
		) { [weak self] note in
			self?.sessionEnded(note.object as? NSObject, failed: true)
		})
	}

	// MARK: - Helpers

	static func hostname(of bookmark: ComputerBookmark) -> String {
		(bookmark.params?.value(forKey: "hostname") as? String) ?? ""
	}

	static func port(of bookmark: ComputerBookmark) -> Int {
		(bookmark.params?.value(forKey: "port") as? NSNumber)?.intValue ?? 3389
	}

	static func title(of bookmark: ComputerBookmark) -> String {
		let label = bookmark.label ?? ""
		return label.isEmpty ? hostname(of: bookmark) : label
	}

	static func vaultKey(forHost host: String) -> String { "rdp:\(host)" }

	func hasSavedCredentials(for bookmark: ComputerBookmark) -> Bool {
		_ = credentialsRevision
		let host = Self.hostname(of: bookmark)
		return !host.isEmpty && CredentialVault.hasCredentials(forKey: Self.vaultKey(forHost: host))
	}

	func forgetCredentials(forHost host: String) {
		CredentialVault.delete(forKey: Self.vaultKey(forHost: host))
		credentialsRevision += 1
	}

	func credentialsChanged() {
		credentialsRevision += 1
	}

	// MARK: - Sessions

	func connect(_ bookmark: ComputerBookmark) {
		guard let nav = navigationController else { return }
		let session = RDPAppBridge.startSession(with: bookmark, navigationController: nav)
		sessions.append(session)
	}

	func quickConnect(to rawHost: String) {
		let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !host.isEmpty else { return }
		if !history.contains(host) {
			history.insert(host, at: 0)
			writeHistory()
		}
		connect(makeQuickConnectBookmark(host))
	}

	func makeQuickConnectBookmark(_ host: String) -> ComputerBookmark {
		let bookmark = RDPAppBridge.defaultBookmark()
		bookmark.label = host
		bookmark.params?.setValue(host, forKey: "hostname")
		return bookmark
	}

	func resume(_ session: NSObject) {
		guard let nav = navigationController else { return }
		RDPAppBridge.resumeSession(session, navigationController: nav)
	}

	func disconnect(_ session: NSObject) {
		RDPAppBridge.disconnectSession(session)
	}

	private func sessionEnded(_ session: NSObject?, failed: Bool) {
		guard let session = session else { return }
		sessions.removeAll { $0 === session }
		credentialsRevision += 1

		if failed {
			failureMessage = String(format: L("無法連線到 %@。請確認主機位址、網路與登入資訊。"),
			                        RDPAppBridge.nameOfSession(session))
			return
		}

		// offer to keep a quick-connect bookmark
		if let bookmark = RDPAppBridge.bookmarkOfSession(session),
		   !bookmarks.contains(where: { $0 === bookmark || $0.uuid == bookmark.uuid }) {
			pendingSaveBookmark = bookmark
		}
	}

	// MARK: - Editing bookmarks

	func save(_ bookmark: ComputerBookmark) {
		if (bookmark.label ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
			bookmark.label = Self.hostname(of: bookmark)
		}
		if let index = bookmarks.firstIndex(where: { $0.uuid == bookmark.uuid }) {
			bookmarks[index] = bookmark
		} else {
			bookmarks.append(bookmark)
		}

		let host = Self.hostname(of: bookmark)
		if let index = history.firstIndex(of: host) {
			history.remove(at: index)
			writeHistory()
		}
		writeBookmarks()
	}

	func duplicate(_ bookmark: ComputerBookmark) {
		let copy = RDPAppBridge.duplicate(of: bookmark)
		copy.label = String(format: L("%@ 副本"), Self.title(of: bookmark))
		bookmarks.append(copy)
		writeBookmarks()
	}

	func delete(_ bookmark: ComputerBookmark) {
		bookmarks.removeAll { $0.uuid == bookmark.uuid }
		writeBookmarks()

		// drop saved credentials unless another bookmark still uses this host
		let host = Self.hostname(of: bookmark)
		if !host.isEmpty && !bookmarks.contains(where: { Self.hostname(of: $0) == host }) {
			forgetCredentials(forHost: host)
		}
	}

	func moveBookmarks(from source: IndexSet, to destination: Int) {
		bookmarks.move(fromOffsets: source, toOffset: destination)
		writeBookmarks()
	}

	func deleteHistory(_ host: String) {
		history.removeAll { $0 == host }
		writeHistory()
	}

	func clearHistory() {
		history.removeAll()
		writeHistory()
	}

	// MARK: - Persistence (same files as the classic UI)

	private static var documentsURL: URL {
		FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
	}

	private static var bookmarksURL: URL {
		documentsURL.appendingPathComponent("com.freerdp.ifreerdp.bookmarks.plist")
	}

	private static var historyURL: URL {
		documentsURL.appendingPathComponent("com.freerdp.ifreerdp.connection_history.plist")
	}

	private func writeBookmarks() {
		Self.write(bookmarks, to: Self.bookmarksURL)
	}

	private func writeHistory() {
		Self.write(history, to: Self.historyURL)
	}

	private static func write(_ array: [Any], to url: URL) {
		guard let data = try? NSKeyedArchiver.archivedData(
			withRootObject: array as NSArray, requiringSecureCoding: true)
		else { return }
		try? data.write(to: url, options: .atomic)
	}

	private static func readArray(from url: URL) -> [Any]? {
		guard let data = try? Data(contentsOf: url) else { return nil }
		let classes: [AnyClass] = [
			NSArray.self, ComputerBookmark.self, ConnectionParams.self, NSDictionary.self,
			NSString.self, NSNumber.self, NSData.self,
		]
		let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data)
		return decoded as? [Any]
	}
}
