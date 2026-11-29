/*
 SwiftUI application settings and about page.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import SwiftUI

@available(iOS 16.0, *)
struct SettingsView: View {
	@ObservedObject var store: BookmarkStore

	@AppStorage("ui.swap_mouse_buttons") private var swapMouseButtons = false
	@AppStorage("ui.invert_trackpad") private var invertTrackpad = false
	@AppStorage("ui.invert_wheel") private var invertWheel = false
	@AppStorage("ui.tap_drag") private var tapDrag = true
	@AppStorage("ui.avoid_screen_edges") private var avoidScreenEdges = true
	@AppStorage("security.accept_certificates") private var acceptCertificates = false
	@AppStorage("ui.desktop_scale") private var desktopScale = 0
	@AppStorage("ui.trackpad_pinch") private var trackpadPinch = 0
	@AppStorage("ui.pointer_lock") private var pointerLock = true
	@AppStorage("ui.fn_layer") private var fnLayer = true
	@AppStorage("ui.input_debug") private var inputDebug = false
	@AppStorage("ui.pointer_speed") private var pointerSpeed = 1.6
	@AppStorage("ui.pointer_acceleration") private var pointerAcceleration = true
	@AppStorage("ui.wheel_speed") private var wheelSpeed = 1.0
	@AppStorage("ui.menu_gesture") private var menuGesture = true
	@AppStorage("ui.menu_gesture_duration") private var menuGestureDuration = 3.0

	@State private var savedLogins: [String] = []
	@State private var certificateMessage: String?
	@State private var confirmClearLogins = false

	private var appVersion: String {
		let info = Bundle.main.infoDictionary
		return (info?["CFBundleShortVersionString"] as? String) ?? "-"
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					Toggle(isOn: $swapMouseButtons) {
						Label("對調滑鼠左右鍵", systemImage: "computermouse")
					}
					Toggle(isOn: $invertTrackpad) {
						Label("觸控板反向捲動", systemImage: "rectangle.and.hand.point.up.left")
					}
					Toggle(isOn: $invertWheel) {
						Label("滑鼠滾輪反向捲動", systemImage: "computermouse")
					}
					Toggle(isOn: $tapDrag) {
						Label("點兩下後拖曳", systemImage: "hand.tap")
					}
					Toggle(isOn: $pointerLock) {
						Label("鎖定指標", systemImage: "cursorarrow.rays")
					}
					if pointerLock {
						VStack(alignment: .leading, spacing: 6) {
							HStack {
								Label("指標速度", systemImage: "speedometer")
								Spacer()
								Text(String(format: "%.1f×", pointerSpeed))
									.foregroundStyle(.secondary)
									.monospacedDigit()
							}
							Slider(value: $pointerSpeed, in: 0.5...4.0, step: 0.1)
						}
						Toggle(isOn: $pointerAcceleration) {
							Label("指標加速", systemImage: "hare")
						}
					}
					VStack(alignment: .leading, spacing: 6) {
						HStack {
							Label("捲動速度", systemImage: "scroll")
							Spacer()
							Text(String(format: "%.1f×", wheelSpeed))
								.foregroundStyle(.secondary)
								.monospacedDigit()
						}
						Slider(value: $wheelSpeed, in: 0.25...2.0, step: 0.25)
					}
					Picker(selection: $trackpadPinch) {
						Text("Windows 縮放（Ctrl＋滾輪）").tag(0)
						Text("放大 iPad 上的畫面").tag(1)
					} label: {
						Label("觸控板捏合", systemImage: "arrow.up.left.and.arrow.down.right")
					}
					if UIDevice.current.userInterfaceIdiom == .phone {
						Toggle(isOn: $avoidScreenEdges) {
							Label("避開螢幕邊緣", systemImage: "iphone.gen3")
						}
					}
				} header: {
					Text("操作")
				} footer: {
					Text("預設觸控板跟 iPad 一樣（手指往上推，頁面往上走），滑鼠滾輪跟 Windows 一樣；不習慣再各自打開反向。「點兩下後拖曳」跟 Windows 筆電觸控板一樣：輕點一下再馬上按住就能拖曳；代價是單擊會晚約 0.25 秒送出。")
					Text("巧控鍵盤觸控板：雙指上下左右滑動可以平順捲動，捏合可以縮放。三指、四指手勢由 iPadOS 使用，無法傳到 Windows。「鎖定指標」會完全隱藏 iPad 指標（螢幕邊緣也不會出現），需要全螢幕使用；開啟時捏合縮放無法使用。")
				}

				Section {
					Picker(selection: $desktopScale) {
						ForEach(desktopScaleOptions, id: \.self) { value in
							Text(desktopScaleTitle(value)).tag(value)
						}
					} label: {
						Label("顯示比例", systemImage: "textformat.size")
					}
					Toggle(isOn: $menuGesture) {
						Label("三指長按開啟選單", systemImage: "hand.raised.fingers.spread")
					}
					if menuGesture {
						Picker(selection: $menuGestureDuration) {
							Text("1 秒").tag(1.0)
							Text("2 秒").tag(2.0)
							Text("3 秒").tag(3.0)
						} label: {
							Label("長按時間", systemImage: "timer")
						}
					}
				} header: {
					Text("連線畫面")
				} footer: {
					Text("顯示比例就是 Windows 的「縮放」設定，「自動」會讓文字大小接近 iPad 原生 App。連線時用三指長按開啟選單，可以叫出鍵盤、送出 Ctrl+Alt+Del、調整比例或結束連線；關閉後改用三指點一下顯示舊版工具列。")
				}

				Section {
					Toggle(isOn: $fnLayer) {
						Label("Control＋Option 功能鍵", systemImage: "command")
					}
					Toggle(isOn: $inputDebug) {
						Label("顯示輸入除錯資訊", systemImage: "ladybug")
					}
					NavigationLink {
						KeyTesterView()
					} label: {
						Label("按鍵測試", systemImage: "keyboard")
					}
				} header: {
					Text("鍵盤")
				} footer: {
					Text("按住 Control＋Option 再按：1–0、-、= 送出 F1–F12，` 送出 Esc，刪除鍵送出 Delete，方向鍵送出 Home／End／Page Up／Page Down，P 送出 Print Screen，空白鍵送出 Win＋空白鍵（切換輸入法）。")
				}

				Section {
					if savedLogins.isEmpty {
						Text("目前沒有儲存的登入資訊")
							.foregroundStyle(.secondary)
					} else {
						ForEach(savedLogins, id: \.self) { key in
							Label(Self.describe(key), systemImage: "faceid")
						}
						.onDelete { offsets in
							for index in offsets { CredentialVault.delete(forKey: savedLogins[index]) }
							reloadLogins()
						}
						Button("全部清除", role: .destructive) { confirmClearLogins = true }
					}
				} header: {
					Text("\(CredentialVault.biometryName) 登入")
				} footer: {
					Text("連線時勾選「記住帳號密碼」的電腦會出現在這裡。資料只存在這台裝置的鑰匙圈。往左滑可以刪除。")
				}

				Section {
					Toggle(isOn: $acceptCertificates) {
						Label("接受所有伺服器憑證", systemImage: "checkmark.shield")
					}
					Button {
						certificateMessage = RDPAppBridge.clearCertificateCache()
							? L("憑證快取已清除。") : L("清除憑證快取時發生錯誤。")
					} label: {
						Label("清除憑證快取", systemImage: "trash")
					}
				} header: {
					Text("安全性")
				} footer: {
					Text("開啟「接受所有伺服器憑證」後不會再提醒你憑證有問題，只建議在信任的網路使用。")
				}

				Section {
					LabeledContent("版本", value: appVersion)
					LabeledContent("FreeRDP", value: RDPAppBridge.freerdpVersion())
					Link(destination: URL(string: "https://github.com/FreeRDP/FreeRDP")!) {
						Label("FreeRDP 專案網站", systemImage: "safari")
					}
					Link(destination: URL(string: "https://github.com/shuili1013/FreeRDP-for-ios")!) {
						Label("這個版本的原始碼", systemImage: "chevron.left.forwardslash.chevron.right")
					}
				} header: {
					Text("關於")
				} footer: {
					Text("FreeRDP 以 Apache License 2.0 授權，iOS 用戶端部分以 MPL 2.0 授權。")
				}
			}
			.navigationTitle("設定")
			.onAppear(perform: reloadLogins)
			.onReceive(store.$credentialsRevision) { _ in reloadLogins() }
			.alert("憑證快取", isPresented: certificateAlertBinding) {
				Button("好", role: .cancel) { certificateMessage = nil }
			} message: {
				Text(certificateMessage ?? "")
			}
			.confirmationDialog("清除所有已儲存的登入？", isPresented: $confirmClearLogins,
			                    titleVisibility: .visible) {
				Button("全部清除", role: .destructive) {
					savedLogins.forEach { CredentialVault.delete(forKey: $0) }
					reloadLogins()
				}
			}
		}
	}

	private var certificateAlertBinding: Binding<Bool> {
		Binding(get: { certificateMessage != nil }, set: { if !$0 { certificateMessage = nil } })
	}

	private func reloadLogins() {
		savedLogins = CredentialVault.allKeys()
	}

	static func describe(_ key: String) -> String {
		if key.hasPrefix("rdp:") { return String(key.dropFirst(4)) }
		if key.hasPrefix("gw:") { return L("閘道 ") + String(key.dropFirst(3)) }
		return key
	}
}
