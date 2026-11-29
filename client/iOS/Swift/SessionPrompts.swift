/*
 SwiftUI replacements for the connecting HUD and the credentials prompt.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import SwiftUI
import UIKit

// MARK: - Objective-C entry points

@MainActor
@objc(RDPModernUI)
final class ModernUI: NSObject {
	/// A full-size, transparent view controller showing the connecting card.
	@objc(makeConnectingControllerWithTitle:subtitle:cancel:)
	static func makeConnectingController(title: String, subtitle: String?,
	                                     cancel: @escaping () -> Void) -> UIViewController {
		let host = UIHostingController(
			rootView: ConnectingOverlay(title: title, subtitle: subtitle ?? "", onCancel: cancel))
		host.view.backgroundColor = .clear
		return host
	}

	/// Presents the credentials sheet. `completion(ok, username, password, domain, remember)`.
	@objc(presentCredentialsPromptFrom:host:username:password:domain:isPin:canRemember:remember:completion:)
	static func presentCredentialsPrompt(
		from presenter: UIViewController, host: String, username: String, password: String,
		domain: String, isPin: Bool, canRemember: Bool, remember: Bool,
		completion: @escaping (Bool, String, String, String, Bool) -> Void
	) {
		let model = CredentialsModel(
			host: host, username: username, password: password, domain: domain, isPin: isPin,
			canRemember: canRemember && CredentialVault.isAvailable, remember: remember,
			biometryName: CredentialVault.biometryName)

		let controller = UIHostingController(rootView: CredentialsSheet(model: model))
		controller.modalPresentationStyle = .formSheet
		controller.isModalInPresentation = true
		if let sheet = controller.sheetPresentationController {
			sheet.detents = [.large()]
			sheet.prefersGrabberVisible = false
		}

		var finished = false
		model.finish = { [weak controller] ok in
			guard !finished else { return }
			finished = true
			controller?.dismiss(animated: true)
			completion(ok, model.username, model.password, model.domain, model.remember)
		}

		var top = presenter
		while let presented = top.presentedViewController { top = presented }
		top.present(controller, animated: true)
	}
}

extension ModernUI {
	/// Session menu opened with the three finger long press.
	@objc(presentSessionMenuFrom:title:scale:onAction:onScale:)
	static func presentSessionMenu(
		from presenter: UIViewController, title: String, scale: Int,
		onAction: @escaping (String) -> Void, onScale: @escaping (Int) -> Void
	) {
		weak var controller: UIViewController?
		let view = SessionMenuView(
			title: title, scale: scale,
			onAction: { action in
				controller?.dismiss(animated: true) { onAction(action) }
			},
			onScale: onScale,
			onClose: { controller?.dismiss(animated: true) })
		let host = UIHostingController(rootView: view)
		host.modalPresentationStyle = .formSheet
		if let sheet = host.sheetPresentationController {
			sheet.detents = [.medium(), .large()]
			sheet.prefersGrabberVisible = true
		}
		controller = host
		presenter.present(host, animated: true)
	}
}

let desktopScaleOptions: [Int] = [0, 100, 125, 150, 175, 200, 225, 250, 300]

func desktopScaleTitle(_ value: Int) -> String {
	value == 0 ? L("自動（符合裝置）") : "\(value)%"
}

struct SessionMenuView: View {
	let title: String
	@State var scale: Int
	let onAction: (String) -> Void
	let onScale: (Int) -> Void
	let onClose: () -> Void

	private let columns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

	var body: some View {
		NavigationContainer {
			List {
				Section {
					LazyVGrid(columns: columns, spacing: 12) {
						tile("鍵盤", "keyboard", "keyboard", .blue)
						tile("開始功能表", "square.grid.2x2", "win", .indigo)
						tile("工作檢視", "rectangle.split.3x1", "taskview", .teal)
						tile("Ctrl+Alt+Del", "lock.shield", "ctrlaltdel", .orange)
						tile("切換輸入法", "globe", "winspace", .green)
						tile("Esc", "escape", "esc", .purple)
						tile("回到清單", "rectangle.stack", "home", .gray)
						tile("中斷連線", "xmark.circle", "disconnect", .red)
					}
					.padding(.vertical, 6)
				}
				.listRowBackground(Color.clear)
				.listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

				Section {
					Picker(selection: $scale) {
						ForEach(desktopScaleOptions, id: \.self) { value in
							Text(desktopScaleTitle(value)).tag(value)
						}
					} label: {
						Label("Windows 縮放比例", systemImage: "textformat.size")
					}
					.onChange(of: scale) { value in onScale(value) }
				} header: {
					Text("顯示比例")
				} footer: {
					Text("立即套用到這次連線。預設值可以在「設定」裡調整。")
				}
			}
			.navigationTitle(title)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button("完成", action: onClose)
				}
			}
		}
	}

	private func tile(_ title: String, _ icon: String, _ action: String, _ color: Color) -> some View {
		Button {
			onAction(action)
		} label: {
			VStack(spacing: 8) {
				Image(systemName: icon)
					.font(.system(size: 24, weight: .semibold))
					.foregroundStyle(color)
					.frame(height: 30)
				Text(LocalizedStringKey(title))
					.font(.footnote.weight(.medium))
					.foregroundStyle(.primary)
					.lineLimit(1)
					.minimumScaleFactor(0.8)
			}
			.frame(maxWidth: .infinity, minHeight: 84)
			.background(Color(uiColor: .secondarySystemGroupedBackground),
			            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
		}
		.buttonStyle(.plain)
	}
}

// MARK: - Connecting overlay

struct ConnectingOverlay: View {
	let title: String
	let subtitle: String
	let onCancel: () -> Void

	@State private var appeared = false

	var body: some View {
		ZStack {
			Color.black.opacity(0.35)
				.ignoresSafeArea()

			VStack(spacing: 18) {
				ZStack {
					Circle()
						.fill(Color.accentColor.opacity(0.15))
						.frame(width: 72, height: 72)
					Image(systemName: "desktopcomputer")
						.font(.system(size: 30, weight: .medium))
						.foregroundStyle(Color.accentColor)
				}

				VStack(spacing: 6) {
					HStack(spacing: 10) {
						ProgressView()
						Text(title)
							.font(.headline)
					}
					if !subtitle.isEmpty {
						Text(subtitle)
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.lineLimit(1)
							.truncationMode(.middle)
					}
				}

				Button(role: .cancel, action: onCancel) {
					Text("取消")
						.font(.body.weight(.semibold))
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.bordered)
				.controlSize(.large)
				.tint(.red)
			}
			.padding(28)
			.frame(width: 280)
			.modifier(CardBackground())
			.scaleEffect(appeared ? 1 : 0.96)
		}
		.onAppear {
			withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { appeared = true }
		}
	}
}

/// Liquid Glass on iOS 26, material card on older systems.
struct CardBackground: ViewModifier {
	func body(content: Content) -> some View {
		#if compiler(>=6.2)
		if #available(iOS 26.0, *) {
			content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
		} else {
			legacy(content)
		}
		#else
		legacy(content)
		#endif
	}

	private func legacy(_ content: Content) -> some View {
		content
			.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
			.shadow(color: .black.opacity(0.25), radius: 24, y: 8)
	}
}

// MARK: - Credentials sheet

final class CredentialsModel: ObservableObject {
	let host: String
	let isPin: Bool
	let canRemember: Bool
	let biometryName: String
	@Published var username: String
	@Published var password: String
	@Published var domain: String
	@Published var remember: Bool
	var finish: (Bool) -> Void = { _ in }

	init(host: String, username: String, password: String, domain: String, isPin: Bool,
	     canRemember: Bool, remember: Bool, biometryName: String) {
		self.host = host
		self.username = username
		self.password = password
		self.domain = domain
		self.isPin = isPin
		self.canRemember = canRemember
		self.remember = canRemember && remember
		self.biometryName = biometryName
	}

	var canSubmit: Bool {
		isPin ? !password.isEmpty : !username.trimmingCharacters(in: .whitespaces).isEmpty
	}
}

struct CredentialsSheet: View {
	@ObservedObject var model: CredentialsModel
	@State private var showPassword = false
	@FocusState private var focus: Field?

	enum Field { case username, password, domain }

	var body: some View {
		NavigationContainer {
			Form {
				Section {
					header
				}
				.listRowBackground(Color.clear)

				Section {
					if !model.isPin {
						LabeledField(icon: "person.fill") {
							TextField("使用者名稱", text: $model.username)
								.textContentType(.username)
								.textInputAutocapitalization(.never)
								.autocorrectionDisabled()
								.focused($focus, equals: .username)
								.submitLabel(.next)
								.onSubmit { focus = .password }
						}
					}

					LabeledField(icon: model.isPin ? "number" : "key.fill") {
						HStack {
							Group {
								if showPassword {
									TextField(LocalizedStringKey(model.isPin ? "PIN" : "密碼"), text: $model.password)
								} else {
									SecureField(LocalizedStringKey(model.isPin ? "PIN" : "密碼"), text: $model.password)
								}
							}
							.textContentType(.password)
							.textInputAutocapitalization(.never)
							.autocorrectionDisabled()
							.focused($focus, equals: .password)
							.submitLabel(model.isPin ? .go : .next)
							.onSubmit {
								if model.isPin { submit() } else { focus = .domain }
							}

							Button {
								showPassword.toggle()
							} label: {
								Image(systemName: showPassword ? "eye.slash" : "eye")
									.foregroundStyle(.secondary)
							}
							.buttonStyle(.plain)
						}
					}

					if !model.isPin {
						LabeledField(icon: "building.2.fill") {
							TextField("網域（選填）", text: $model.domain)
								.textInputAutocapitalization(.never)
								.autocorrectionDisabled()
								.focused($focus, equals: .domain)
								.submitLabel(.go)
								.onSubmit(submit)
						}
					}
				}

				if model.canRemember {
					Section {
						Toggle(isOn: $model.remember) {
							Label("記住帳號密碼", systemImage: biometryIcon)
						}
					} footer: {
						Text("帳號密碼會加密存在這台裝置的鑰匙圈中，下次連線只需用 \(model.biometryName) 驗證。")
					}
				}

				Section {
					Button(action: submit) {
						Text("登入")
							.font(.body.weight(.semibold))
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.borderedProminent)
					.controlSize(.large)
					.disabled(!model.canSubmit)
				}
				.listRowBackground(Color.clear)
				.listRowInsets(EdgeInsets())
			}
			.navigationTitle(LocalizedStringKey(model.isPin ? "輸入 PIN" : "登入"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("取消") { model.finish(false) }
				}
			}
			.onAppear {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
					if model.isPin || !model.username.isEmpty {
						focus = .password
					} else {
						focus = .username
					}
				}
			}
		}
	}

	private var header: some View {
		VStack(spacing: 10) {
			Image(systemName: "desktopcomputer")
				.font(.system(size: 44, weight: .regular))
				.foregroundStyle(Color.accentColor)
				.padding(.top, 8)
			Text(model.host)
				.font(.title3.weight(.semibold))
				.multilineTextAlignment(.center)
				.lineLimit(2)
			Text(LocalizedStringKey(model.isPin ? "請輸入智慧卡 PIN 碼" : "請輸入這台電腦的登入資訊"))
				.font(.subheadline)
				.foregroundStyle(.secondary)
		}
		.frame(maxWidth: .infinity)
	}

	private var biometryIcon: String {
		switch model.biometryName {
		case "Face ID": return "faceid"
		case "Touch ID": return "touchid"
		case "Optic ID": return "opticid"
		default: return "lock.fill"
		}
	}

	private func submit() {
		guard model.canSubmit else { return }
		model.finish(true)
	}
}

// MARK: - Small building blocks

struct LabeledField<Content: View>: View {
	let icon: String
	@ViewBuilder var content: Content

	var body: some View {
		HStack(spacing: 12) {
			Image(systemName: icon)
				.foregroundStyle(.secondary)
				.frame(width: 22)
			content
		}
	}
}

/// NavigationStack on iOS 16+, NavigationView before.
struct NavigationContainer<Content: View>: View {
	@ViewBuilder var content: Content

	var body: some View {
		if #available(iOS 16.0, *) {
			NavigationStack { content }
		} else {
			NavigationView { content }.navigationViewStyle(.stack)
		}
	}
}
