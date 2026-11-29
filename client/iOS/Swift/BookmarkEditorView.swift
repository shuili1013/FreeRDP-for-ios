/*
 SwiftUI editor for a saved connection (bookmark).

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import SwiftUI

/// Bindings onto the key/value store of a bookmark's ConnectionParams.
final class BookmarkDraft: ObservableObject {
	let bookmark: ComputerBookmark

	init(_ bookmark: ComputerBookmark) {
		self.bookmark = bookmark
	}

	private var params: ConnectionParams? { bookmark.params }

	func raw(_ keyPath: String) -> Any? {
		params?.value(forKeyPath: keyPath)
	}

	func set(_ value: Any?, _ keyPath: String) {
		objectWillChange.send()
		params?.setValue(value, forKeyPath: keyPath)
	}

	func string(_ keyPath: String) -> Binding<String> {
		Binding(get: { (self.raw(keyPath) as? String) ?? "" },
		        set: { self.set($0, keyPath) })
	}

	func int(_ keyPath: String, default fallback: Int = 0) -> Binding<Int> {
		Binding(get: { (self.raw(keyPath) as? NSNumber)?.intValue ?? fallback },
		        set: { self.set(NSNumber(value: $0), keyPath) })
	}

	func bool(_ keyPath: String) -> Binding<Bool> {
		Binding(get: { (self.raw(keyPath) as? NSNumber)?.boolValue ?? false },
		        set: { self.set(NSNumber(value: $0), keyPath) })
	}

	var label: Binding<String> {
		Binding(get: { self.bookmark.label ?? "" },
		        set: { self.objectWillChange.send(); self.bookmark.label = $0 })
	}

	var hostname: String {
		((raw("hostname") as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
	}
}

// MARK: - Option tables

struct ResolutionOption: Hashable {
	let type: Int  // TSXScreenOptions
	let width: Int
	let height: Int

	static let fit = ResolutionOption(type: 1, width: 0, height: 0)
	static let fit75 = ResolutionOption(type: 3, width: 0, height: 0)
	static let fit50 = ResolutionOption(type: 4, width: 0, height: 0)
	static let custom = ResolutionOption(type: 2, width: 0, height: 0)

	static let fixedSizes: [[Int]] = [
		[640, 480], [800, 600], [1024, 768], [1280, 1024], [1440, 900], [1440, 1050],
		[1600, 1200], [1920, 1080], [1920, 1200],
	]

	static let all: [ResolutionOption] =
		[fit, fit75, fit50] + fixedSizes.map { ResolutionOption(type: 0, width: $0[0], height: $0[1]) }
		+ [custom]

	var title: String {
		switch type {
		case 1: return L("符合螢幕")
		case 3: return L("符合螢幕（75%）")
		case 4: return L("符合螢幕（50%）")
		case 2: return L("自訂")
		default: return "\(width) × \(height)"
		}
	}
}

struct ValueOption: Hashable {
	let value: Int
	let title: String
}

struct ToggleOption: Hashable {
	let key: String
	let title: String
	let icon: String
}

let colorDepthOptions: [ValueOption] = [
	ValueOption(value: 32, title: L("最高品質（32 位元）")),
	ValueOption(value: 24, title: L("全彩（24 位元）")),
	ValueOption(value: 16, title: L("高彩（16 位元）")),
	ValueOption(value: 15, title: L("高彩（15 位元）")),
	ValueOption(value: 8, title: L("256 色（8 位元）")),
]

let securityOptions: [ValueOption] = [
	ValueOption(value: 0, title: L("自動")),
	ValueOption(value: 3, title: L("NLA")),
	ValueOption(value: 2, title: L("TLS")),
	ValueOption(value: 1, title: L("RDP")),
]

let performanceOptions: [ToggleOption] = [
	ToggleOption(key: "perf_gfx", title: L("GFX 圖形管線"), icon: "square.stack.3d.up"),
	ToggleOption(key: "perf_h264", title: L("H.264 影像編碼"), icon: "film"),
	ToggleOption(key: "perf_remotefx", title: L("RemoteFX"), icon: "sparkles.tv"),
	ToggleOption(key: "perf_show_desktop", title: L("桌面背景"), icon: "photo"),
	ToggleOption(key: "perf_font_smoothing", title: L("字型平滑"), icon: "textformat"),
	ToggleOption(key: "perf_desktop_composition", title: L("桌面組合（透明效果）"), icon: "square.on.square"),
	ToggleOption(key: "perf_window_dragging", title: L("拖曳時顯示視窗內容"), icon: "macwindow.on.rectangle"),
	ToggleOption(key: "perf_menu_animation", title: L("選單動畫"), icon: "list.bullet.rectangle"),
	ToggleOption(key: "perf_windows_themes", title: L("視覺樣式"), icon: "paintpalette"),
]

// MARK: - Editor

@available(iOS 16.0, *)
struct BookmarkEditorView: View {
	@ObservedObject var store: BookmarkStore
	@StateObject private var draft: BookmarkDraft
	let isNew: Bool

	@Environment(\.dismiss) private var dismiss
	@State private var showPassword = false
	@State private var savedLoginRevision = 0
	@State private var discarded = false
	@State private var committed = false

	init(store: BookmarkStore, bookmark: ComputerBookmark, isNew: Bool) {
		self.store = store
		self.isNew = isNew
		_draft = StateObject(wrappedValue: BookmarkDraft(bookmark))
	}

	private var hasSavedLogin: Bool {
		_ = savedLoginRevision
		return !draft.hostname.isEmpty
			&& CredentialVault.hasCredentials(forKey: BookmarkStore.vaultKey(forHost: draft.hostname))
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("名稱（選填）", text: draft.label)
					TextField("主機名稱或 IP 位址", text: draft.string("hostname"))
						.keyboardType(.URL)
						.textContentType(.URL)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
					LabeledContent("連接埠") {
						TextField("3389", value: draft.int("port", default: 3389), format: .number.grouping(.never))
							.keyboardType(.numberPad)
							.multilineTextAlignment(.trailing)
					}
				} header: {
					Text("電腦")
				}

				Section {
					TextField("使用者名稱", text: draft.string("username"))
						.textContentType(.username)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
					HStack {
						Group {
							if showPassword {
								TextField("密碼", text: draft.string("password"))
							} else {
								SecureField("密碼", text: draft.string("password"))
							}
						}
						.textContentType(.password)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						Button {
							showPassword.toggle()
						} label: {
							Image(systemName: showPassword ? "eye.slash" : "eye")
								.foregroundStyle(.secondary)
						}
						.buttonStyle(.borderless)
					}
					TextField("網域（選填）", text: draft.string("domain"))
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()

					if hasSavedLogin {
						HStack {
							Label("已用 \(CredentialVault.biometryName) 儲存登入", systemImage: "faceid")
								.foregroundStyle(.green)
							Spacer()
							Button("清除", role: .destructive) {
								store.forgetCredentials(forHost: draft.hostname)
								savedLoginRevision += 1
							}
							.buttonStyle(.borderless)
						}
					}
				} header: {
					Text("登入")
				} footer: {
					Text("密碼可以留空：連線時會詢問，並可選擇用 \(CredentialVault.biometryName) 記住。")
				}

				Section("畫面") {
					Picker("解析度", selection: resolutionBinding) {
						ForEach(ResolutionOption.all, id: \.self) { option in
							Text(option.title).tag(option)
						}
					}
					if draft.int("screen_resolution_type").wrappedValue == 2 {
						LabeledContent("寬度") {
							TextField("1024", value: draft.int("width"), format: .number.grouping(.never))
								.keyboardType(.numberPad)
								.multilineTextAlignment(.trailing)
						}
						LabeledContent("高度") {
							TextField("768", value: draft.int("height"), format: .number.grouping(.never))
								.keyboardType(.numberPad)
								.multilineTextAlignment(.trailing)
						}
					}
					Picker("色彩", selection: draft.int("colors", default: 32)) {
						ForEach(colorDepthOptions, id: \.self) { option in
							Text(option.title).tag(option.value)
						}
					}
				}

				Section {
					Picker(selection: draft.int("audio_mode")) {
						Text("在這台裝置播放").tag(0)
						Text("留在遠端電腦").tag(1)
						Text("不播放").tag(2)
					} label: {
						Label("音訊", systemImage: "speaker.wave.2")
					}
				}

				Section {
					NavigationLink {
						PerformanceSettingsView(draft: draft, prefix: "")
							.navigationTitle("效能")
					} label: {
						Label("效能", systemImage: "gauge.with.dots.needle.67percent")
					}
					NavigationLink {
						GatewaySettingsView(draft: draft)
					} label: {
						HStack {
							Label("遠端桌面閘道", systemImage: "network.badge.shield.half.filled")
							Spacer()
							Text(LocalizedStringKey(draft.bool("enable_tsg_settings").wrappedValue ? "開啟" : "關閉"))
								.foregroundStyle(.secondary)
						}
					}
					NavigationLink {
						AdvancedSettingsView(draft: draft)
					} label: {
						Label("進階", systemImage: "wrench.and.screwdriver")
					}
				}
			}
			.navigationTitle(LocalizedStringKey(isNew ? "新增連線" : "編輯連線"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				if isNew {
					ToolbarItem(placement: .cancellationAction) {
						Button("取消") {
							discarded = true
							dismiss()
						}
					}
				}
				ToolbarItem(placement: .confirmationAction) {
					Button(LocalizedStringKey(isNew ? "新增" : "完成")) {
						commit()
						dismiss()
					}
					.fontWeight(.semibold)
					.disabled(draft.hostname.isEmpty)
				}
			}
			// existing connections save every change, also when the sheet is swiped away
			.onDisappear {
				if !isNew && !discarded { commit() }
			}
		}
	}

	private func commit() {
		guard !committed, !draft.hostname.isEmpty else { return }
		committed = true
		draft.set(draft.hostname, "hostname")
		store.save(draft.bookmark)
	}

	private var resolutionBinding: Binding<ResolutionOption> {
		Binding(
			get: {
				let type = draft.int("screen_resolution_type").wrappedValue
				switch type {
				case 1: return .fit
				case 3: return .fit75
				case 4: return .fit50
				case 0:
					let option = ResolutionOption(
						type: 0, width: draft.int("width").wrappedValue,
						height: draft.int("height").wrappedValue)
					return ResolutionOption.all.contains(option) ? option : .custom
				default: return .custom
				}
			},
			set: { option in
				if option.type == 2 {
					if draft.int("width").wrappedValue == 0 { draft.int("width").wrappedValue = 1024 }
					if draft.int("height").wrappedValue == 0 { draft.int("height").wrappedValue = 768 }
				} else if option.type == 0 {
					draft.int("width").wrappedValue = option.width
					draft.int("height").wrappedValue = option.height
				}
				draft.int("screen_resolution_type").wrappedValue = option.type
			})
	}
}

// MARK: - Sub pages

@available(iOS 16.0, *)
struct PerformanceSettingsView: View {
	@ObservedObject var draft: BookmarkDraft
	/// "" for the normal settings, "settings_3g." for the mobile network profile.
	let prefix: String

	var body: some View {
		Form {
			Section {
				ForEach(performanceOptions, id: \.self) { option in
					Toggle(isOn: draft.bool(prefix + option.key)) {
						Label(option.title, systemImage: option.icon)
					}
				}
			} footer: {
				Text("GFX 搭配 H.264 通常最流暢。關閉桌面背景、動畫等效果可以減少頻寬。")
			}
		}
	}
}

@available(iOS 16.0, *)
struct GatewaySettingsView: View {
	@ObservedObject var draft: BookmarkDraft

	var body: some View {
		Form {
			Section {
				Toggle("使用遠端桌面閘道", isOn: draft.bool("enable_tsg_settings"))
			} footer: {
				Text("透過 RD Gateway（TS 閘道）連到內部網路的電腦。")
			}

			if draft.bool("enable_tsg_settings").wrappedValue {
				Section("閘道伺服器") {
					TextField("主機名稱", text: draft.string("tsg_hostname"))
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.keyboardType(.URL)
					LabeledContent("連接埠") {
						TextField("443", value: draft.int("tsg_port", default: 443), format: .number.grouping(.never))
							.keyboardType(.numberPad)
							.multilineTextAlignment(.trailing)
					}
				}
				Section("閘道登入") {
					TextField("使用者名稱", text: draft.string("tsg_username"))
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
					SecureField("密碼", text: draft.string("tsg_password"))
					TextField("網域", text: draft.string("tsg_domain"))
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
				}
			}
		}
		.navigationTitle("遠端桌面閘道")
	}
}

@available(iOS 16.0, *)
struct AdvancedSettingsView: View {
	@ObservedObject var draft: BookmarkDraft

	var body: some View {
		Form {
			Section {
				Picker("安全性", selection: draft.int("security")) {
					ForEach(securityOptions, id: \.self) { option in
						Text(option.title).tag(option.value)
					}
				}
				Toggle("主控台模式", isOn: draft.bool("console"))
			} header: {
				Text("連線")
			}

			Section {
				TextField("程式路徑", text: draft.string("remote_program"))
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
				TextField("工作目錄", text: draft.string("working_dir"))
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
			} header: {
				Text("啟動遠端程式")
			} footer: {
				Text("留空就是一般的完整桌面。")
			}

			Section {
				Toggle("行動網路使用不同設定", isOn: draft.bool("enable_3g_settings"))
				if draft.bool("enable_3g_settings").wrappedValue {
					Picker("解析度", selection: mobileResolution) {
						ForEach(ResolutionOption.all.filter { $0.type != 2 }, id: \.self) { option in
							Text(option.title).tag(option)
						}
					}
					Picker("色彩", selection: draft.int("settings_3g.colors", default: 16)) {
						ForEach(colorDepthOptions, id: \.self) { option in
							Text(option.title).tag(option.value)
						}
					}
					NavigationLink("行動網路效能") {
						PerformanceSettingsView(draft: draft, prefix: "settings_3g.")
							.navigationTitle("行動網路效能")
					}
				}
			} header: {
				Text("行動網路")
			} footer: {
				Text("沒有連上 Wi-Fi 時改用較省流量的設定。")
			}
		}
		.navigationTitle("進階")
	}

	private var mobileResolution: Binding<ResolutionOption> {
		Binding(
			get: {
				let type = draft.int("settings_3g.screen_resolution_type").wrappedValue
				switch type {
				case 1: return .fit
				case 3: return .fit75
				case 4: return .fit50
				default:
					let option = ResolutionOption(
						type: 0, width: draft.int("settings_3g.width").wrappedValue,
						height: draft.int("settings_3g.height").wrappedValue)
					return ResolutionOption.all.contains(option) ? option : ResolutionOption.all[4]
				}
			},
			set: { option in
				if option.type == 0 {
					draft.int("settings_3g.width").wrappedValue = option.width
					draft.int("settings_3g.height").wrappedValue = option.height
				}
				draft.int("settings_3g.screen_resolution_type").wrappedValue = option.type
			})
	}
}
