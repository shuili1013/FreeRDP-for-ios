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
		let navigation = SessionAwareNavigationController(rootViewController: connections)
		navigation.setNavigationBarHidden(true, animated: false)
		navigation.tabBarItem = UITabBarItem(
			title: L("連線"), image: UIImage(systemName: "desktopcomputer"), tag: 0)
		store.navigationController = navigation

		let settings = UIHostingController(rootView: SettingsView(store: store))
		settings.tabBarItem = UITabBarItem(
			title: L("設定"), image: UIImage(systemName: "gearshape"), tag: 1)

		let tabs = SessionAwareTabBarController()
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

/// Lets the session view decide about the home indicator and edge gestures (full screen).
final class SessionAwareNavigationController: UINavigationController {
	override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }
	override var childForScreenEdgesDeferringSystemGestures: UIViewController? { topViewController }
	override var childForStatusBarHidden: UIViewController? { topViewController }
	override var childViewControllerForPointerLock: UIViewController? { topViewController }
}

final class SessionAwareTabBarController: UITabBarController {
	override var childForHomeIndicatorAutoHidden: UIViewController? { selectedViewController }
	override var childForScreenEdgesDeferringSystemGestures: UIViewController? {
		selectedViewController
	}
	override var childForStatusBarHidden: UIViewController? { selectedViewController }
	override var childViewControllerForPointerLock: UIViewController? { selectedViewController }
}
