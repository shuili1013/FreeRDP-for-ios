/*
 SwiftUI connections list: running sessions, saved connections and quick connect.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import SwiftUI
import UIKit

@available(iOS 16.0, *)
struct ConnectionsView: View {
	@ObservedObject var store: BookmarkStore

	@State private var search = ""
	@State private var editor: EditorRequest?
	@State private var editMode: EditMode = .inactive
	@State private var pendingDelete: ComputerBookmark?

	struct EditorRequest: Identifiable {
		let id = UUID()
		let bookmark: ComputerBookmark
		let isNew: Bool
	}

	private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

	private var filteredBookmarks: [ComputerBookmark] {
		guard !query.isEmpty else { return store.bookmarks }
		let words = query.lowercased().split(separator: " ").map(String.init)
		return store.bookmarks.filter { bookmark in
			let haystack = [
				BookmarkStore.title(of: bookmark),
				BookmarkStore.hostname(of: bookmark),
				(bookmark.params?.value(forKey: "username") as? String) ?? "",
			].joined(separator: " ").lowercased()
			return words.allSatisfy { haystack.contains($0) }
		}
	}

	private var filteredHistory: [String] {
		guard !query.isEmpty else { return store.history }
		return store.history.filter { $0.localizedCaseInsensitiveContains(query) }
	}

	private var isEmpty: Bool {
		store.bookmarks.isEmpty && store.history.isEmpty && store.sessions.isEmpty && query.isEmpty
	}

	var body: some View {
		NavigationStack {
			List {
				if !query.isEmpty {
					quickConnectSection
				}
				if !store.sessions.isEmpty && query.isEmpty {
					sessionsSection
				}
				if !filteredBookmarks.isEmpty {
					bookmarksSection
				}
				if !filteredHistory.isEmpty {
					historySection
				}
			}
			.listStyle(.insetGrouped)
			.overlay {
				if isEmpty { emptyState }
			}
			.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
			            prompt: "搜尋，或輸入主機位址快速連線")
			.textInputAutocapitalization(.never)
			.autocorrectionDisabled()
			.onSubmit(of: .search) {
				if !query.isEmpty { quickConnect(query) }
			}
			.navigationTitle("遠端桌面")
			.toolbar {
				ToolbarItemGroup(placement: .navigationBarTrailing) {
					if editMode.isEditing {
						Button("完成") {
							withAnimation { editMode = .inactive }
						}
						.fontWeight(.semibold)
					} else {
						Menu {
							Button {
								withAnimation { editMode = .active }
							} label: {
								Label("調整順序", systemImage: "arrow.up.arrow.down")
							}
							.disabled(store.bookmarks.count < 2)
							Button(role: .destructive) {
								store.clearHistory()
							} label: {
								Label("清除最近連線", systemImage: "clock.badge.xmark")
							}
							.disabled(store.history.isEmpty)
						} label: {
							Image(systemName: "ellipsis.circle")
						}
						.accessibilityLabel("更多")

						Button {
							editor = EditorRequest(bookmark: RDPAppBridge.defaultBookmark(), isNew: true)
						} label: {
							Image(systemName: "plus")
						}
						.accessibilityLabel("新增連線")
					}
				}
			}
			.environment(\.editMode, $editMode)
			.sheet(item: $editor) { request in
				BookmarkEditorView(store: store, bookmark: request.bookmark, isNew: request.isNew)
			}
			.confirmationDialog(
				"刪除這個連線？", isPresented: deleteDialogBinding, titleVisibility: .visible,
				presenting: pendingDelete
			) { bookmark in
				Button("刪除「\(BookmarkStore.title(of: bookmark))」", role: .destructive) {
					store.delete(bookmark)
				}
			} message: { _ in
				Text("已儲存的 Face ID 登入資訊也會一併刪除。")
			}
			.alert("儲存這個連線？", isPresented: saveAlertBinding, presenting: store.pendingSaveBookmark) {
				bookmark in
				Button("儲存") {
					store.save(bookmark)
					store.pendingSaveBookmark = nil
				}
				Button("不用了", role: .cancel) { store.pendingSaveBookmark = nil }
			} message: { bookmark in
				Text("「\(BookmarkStore.hostname(of: bookmark))」是快速連線，要把它加到我的電腦嗎？")
			}
			.alert("連線失敗", isPresented: failureAlertBinding) {
				Button("好", role: .cancel) { store.failureMessage = nil }
			} message: {
				Text(store.failureMessage ?? "")
			}
		}
	}

	// MARK: Sections

	private var quickConnectSection: some View {
		Section {
			Button {
				quickConnect(query)
			} label: {
				HStack(spacing: 14) {
					IconTile(systemName: "bolt.fill", colors: [.orange, .pink])
					VStack(alignment: .leading, spacing: 2) {
						Text("快速連線")
							.font(.body.weight(.semibold))
							.foregroundStyle(.primary)
						Text(query)
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
					Spacer()
					Image(systemName: "arrow.right.circle.fill")
						.font(.title2)
						.foregroundStyle(Color.accentColor)
				}
				.padding(.vertical, 4)
			}
			.swipeActions(edge: .trailing) {
				Button {
					editor = EditorRequest(bookmark: store.makeQuickConnectBookmark(query), isNew: true)
				} label: {
					Label("儲存", systemImage: "bookmark")
				}
				.tint(.blue)
			}
		}
	}

	private var sessionsSection: some View {
		Section("進行中") {
			ForEach(store.sessions, id: \.self) { session in
				SessionRow(session: session) {
					store.disconnect(session)
				}
				.contentShape(Rectangle())
				.onTapGesture { store.resume(session) }
			}
		}
	}

	private var bookmarksSection: some View {
		Section("我的電腦") {
			ForEach(filteredBookmarks, id: \.uuid) { bookmark in
				BookmarkRow(
					bookmark: bookmark,
					hasSavedLogin: store.hasSavedCredentials(for: bookmark),
					onEdit: { edit(bookmark) }
				)
				.contentShape(Rectangle())
				.onTapGesture {
					if editMode.isEditing { edit(bookmark) } else { store.connect(bookmark) }
				}
				.swipeActions(edge: .trailing, allowsFullSwipe: false) {
					Button(role: .destructive) {
						pendingDelete = bookmark
					} label: {
						Label("刪除", systemImage: "trash")
					}
					Button {
						edit(bookmark)
					} label: {
						Label("編輯", systemImage: "slider.horizontal.3")
					}
					.tint(.gray)
				}
				.contextMenu {
					Button {
						store.connect(bookmark)
					} label: {
						Label("連線", systemImage: "play.fill")
					}
					Button {
						edit(bookmark)
					} label: {
						Label("編輯", systemImage: "slider.horizontal.3")
					}
					Button {
						store.duplicate(bookmark)
					} label: {
						Label("複製", systemImage: "plus.square.on.square")
					}
					if store.hasSavedCredentials(for: bookmark) {
						Button {
							store.forgetCredentials(forHost: BookmarkStore.hostname(of: bookmark))
						} label: {
							Label("清除已儲存的登入", systemImage: "faceid")
						}
					}
					Divider()
					Button(role: .destructive) {
						pendingDelete = bookmark
					} label: {
						Label("刪除", systemImage: "trash")
					}
				}
			}
			.onMove { source, destination in
				guard query.isEmpty else { return }
				store.moveBookmarks(from: source, to: destination)
			}
		}
	}

	private var historySection: some View {
		Section {
			ForEach(filteredHistory, id: \.self) { host in
				HStack(spacing: 14) {
					IconTile(systemName: "clock.arrow.circlepath", colors: [.gray, .secondary])
					Text(host)
						.lineLimit(1)
					Spacer()
				}
				.padding(.vertical, 2)
				.contentShape(Rectangle())
				.onTapGesture { quickConnect(host) }
				.swipeActions(edge: .trailing) {
					Button(role: .destructive) {
						store.deleteHistory(host)
					} label: {
						Label("移除", systemImage: "trash")
					}
					Button {
						editor = EditorRequest(bookmark: store.makeQuickConnectBookmark(host), isNew: true)
					} label: {
						Label("儲存", systemImage: "bookmark")
					}
					.tint(.blue)
				}
			}
		} header: {
			HStack {
				Text("最近連線")
				Spacer()
				if query.isEmpty {
					Button("清除") { store.clearHistory() }
						.font(.footnote)
						.textCase(nil)
				}
			}
		}
	}

	@ViewBuilder
	private var emptyState: some View {
		if #available(iOS 17.0, *) {
			ContentUnavailableView {
				Label("還沒有連線", systemImage: "desktopcomputer")
			} description: {
				Text("點右上角的 ＋ 新增一台電腦，或在上方輸入主機位址快速連線。")
			} actions: {
				Button("新增連線") {
					editor = EditorRequest(bookmark: RDPAppBridge.defaultBookmark(), isNew: true)
				}
				.buttonStyle(.borderedProminent)
			}
		} else {
			VStack(spacing: 12) {
				Image(systemName: "desktopcomputer")
					.font(.system(size: 48))
					.foregroundStyle(.secondary)
				Text("還沒有連線").font(.title2.weight(.semibold))
				Text("點右上角的 ＋ 新增一台電腦，或在上方輸入主機位址快速連線。")
					.multilineTextAlignment(.center)
					.foregroundStyle(.secondary)
					.padding(.horizontal, 40)
			}
		}
	}

	// MARK: Actions & bindings

	private func edit(_ bookmark: ComputerBookmark) {
		editor = EditorRequest(bookmark: RDPAppBridge.editableCopy(of: bookmark), isNew: false)
	}

	private func quickConnect(_ host: String) {
		search = ""
		store.quickConnect(to: host)
	}

	private var deleteDialogBinding: Binding<Bool> {
		Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
	}

	private var saveAlertBinding: Binding<Bool> {
		Binding(get: { store.pendingSaveBookmark != nil && store.isListVisible },
		        set: { if !$0 { store.pendingSaveBookmark = nil } })
	}

	private var failureAlertBinding: Binding<Bool> {
		Binding(get: { store.failureMessage != nil && store.isListVisible },
		        set: { if !$0 { store.failureMessage = nil } })
	}
}

// MARK: - Rows

struct IconTile: View {
	let systemName: String
	let colors: [Color]

	var body: some View {
		ZStack {
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
			Image(systemName: systemName)
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(.white)
		}
		.frame(width: 40, height: 40)
	}
}

struct BookmarkRow: View {
	let bookmark: ComputerBookmark
	let hasSavedLogin: Bool
	let onEdit: () -> Void

	private var subtitle: String {
		let host = BookmarkStore.hostname(of: bookmark)
		let port = BookmarkStore.port(of: bookmark)
		let user = (bookmark.params?.value(forKey: "username") as? String) ?? ""
		var text = port == 3389 ? host : "\(host):\(port)"
		if !user.isEmpty { text = "\(user) @ \(text)" }
		return text
	}

	var body: some View {
		HStack(spacing: 14) {
			IconTile(systemName: "desktopcomputer", colors: [.blue, .indigo])
			VStack(alignment: .leading, spacing: 2) {
				Text(BookmarkStore.title(of: bookmark))
					.font(.body.weight(.semibold))
					.lineLimit(1)
				Text(subtitle)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
			Spacer(minLength: 8)
			if hasSavedLogin {
				Image(systemName: "faceid")
					.foregroundStyle(.green)
					.accessibilityLabel("已儲存登入")
			}
			Button(action: onEdit) {
				Image(systemName: "info.circle")
					.font(.title3)
			}
			.buttonStyle(.borderless)
			.accessibilityLabel("編輯")
		}
		.padding(.vertical, 4)
	}
}

struct SessionRow: View {
	let session: NSObject
	let onDisconnect: () -> Void

	var body: some View {
		HStack(spacing: 14) {
			Group {
				if let image = RDPAppBridge.screenshotOfSession(session, size: CGSize(width: 128, height: 80)) {
					Image(uiImage: image)
						.resizable()
						.aspectRatio(contentMode: .fill)
				} else {
					ZStack {
						Color.accentColor.opacity(0.15)
						Image(systemName: "display")
							.foregroundStyle(Color.accentColor)
					}
				}
			}
			.frame(width: 64, height: 40)
			.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

			VStack(alignment: .leading, spacing: 2) {
				Text(RDPAppBridge.nameOfSession(session))
					.font(.body.weight(.semibold))
					.lineLimit(1)
				HStack(spacing: 5) {
					Circle().fill(.green).frame(width: 7, height: 7)
					Text("連線中，點一下回到桌面")
						.font(.subheadline)
						.foregroundStyle(.secondary)
				}
			}
			Spacer()
			Button(role: .destructive, action: onDisconnect) {
				Image(systemName: "xmark.circle.fill")
					.font(.title2)
					.symbolRenderingMode(.hierarchical)
			}
			.buttonStyle(.borderless)
			.tint(.red)
			.accessibilityLabel("中斷連線")
		}
		.padding(.vertical, 4)
	}
}
