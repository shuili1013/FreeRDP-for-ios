/*
 Shows which keys of a hardware keyboard reach the app (HID usage, modifiers, characters).

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import SwiftUI
import UIKit

final class KeyCaptureView: UIView {
	var onPress: (String) -> Void = { _ in }

	override var canBecomeFirstResponder: Bool { true }

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window != nil {
			DispatchQueue.main.async { self.becomeFirstResponder() }
		}
	}

	private func describe(_ presses: Set<UIPress>, up: Bool) {
		for press in presses {
			guard let key = press.key else { continue }
			var mods = ""
			if key.modifierFlags.contains(.control) { mods += "⌃" }
			if key.modifierFlags.contains(.alternate) { mods += "⌥" }
			if key.modifierFlags.contains(.shift) { mods += "⇧" }
			if key.modifierFlags.contains(.command) { mods += "⌘" }
			if key.modifierFlags.contains(.alphaShift) { mods += "⇪" }
			let chars = key.charactersIgnoringModifiers
			let shown = chars.isEmpty ? "—" : chars.debugDescription
			let code = String(format: "0x%02lX", key.keyCode.rawValue)
			onPress("\(up ? "↑" : "↓") \(code)  \(mods.isEmpty ? "" : mods + " ")\(shown)")
		}
	}

	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		describe(presses, up: false)
	}

	override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		describe(presses, up: true)
	}
}

struct KeyCaptureRepresentable: UIViewRepresentable {
	let onPress: (String) -> Void

	func makeUIView(context: Context) -> KeyCaptureView {
		let view = KeyCaptureView()
		view.onPress = onPress
		return view
	}

	func updateUIView(_ view: KeyCaptureView, context: Context) {
		view.onPress = onPress
	}
}

@available(iOS 16.0, *)
struct KeyTesterView: View {
	@State private var lines: [String] = []

	var body: some View {
		List {
			Section {
				if lines.isEmpty {
					Text("按下外接鍵盤上的任何按鍵…")
						.foregroundStyle(.secondary)
				}
				ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
					Text(verbatim: line)
						.font(.system(.body, design: .monospaced))
				}
			} footer: {
				Text("沒有出現在這裡的按鍵（例如被 iPadOS 拿去用的組合鍵）也無法傳到 Windows。")
			}
		}
		.background(KeyCaptureRepresentable { line in
			lines.insert(line, at: 0)
			if lines.count > 30 { lines.removeLast() }
		})
		.navigationTitle("按鍵測試")
		.toolbar {
			ToolbarItem(placement: .confirmationAction) {
				Button("清除") { lines.removeAll() }
			}
		}
	}
}
