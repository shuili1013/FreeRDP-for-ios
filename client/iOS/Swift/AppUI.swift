/*
 Root of the SwiftUI interface.

 The connections tab keeps a UIKit navigation controller underneath the SwiftUI
 NavigationStack so the (UIKit) session view can still be pushed onto it.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

import SwiftUI
import UIKit

@available(iOS 16.0, *)
@MainActor
@objc(RDPAppUI)
final class AppUI: NSObject {
	@objc static func makeRootController() -> UIViewController {
		let store = BookmarkStore.shared

		let connections = ConnectionsHostingController(rootView: ConnectionsView(store: store))
		let navigation = UINavigationController(rootViewController: connections)
		navigation.setNavigationBarHidden(true, animated: false)
		navigation.tabBarItem = UITabBarItem(
			title: "連線", image: UIImage(systemName: "desktopcomputer"), tag: 0)
		store.navigationController = navigation

		let settings = UIHostingController(rootView: SettingsView(store: store))
		settings.tabBarItem = UITabBarItem(
			title: "設定", image: UIImage(systemName: "gearshape"), tag: 1)

		let tabs = UITabBarController()
		tabs.viewControllers = [navigation, settings]
		return tabs
	}
}

@available(iOS 16.0, *)
final class ConnectionsHostingController: UIHostingController<ConnectionsView> {
	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		// the session view shows the UIKit bar again when it goes away; SwiftUI draws its own
		navigationController?.setNavigationBarHidden(true, animated: animated)
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		BookmarkStore.shared.isListVisible = true
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		BookmarkStore.shared.isListVisible = false
	}
}
