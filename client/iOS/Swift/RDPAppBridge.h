/*
 Small Objective-C facade used by the SwiftUI user interface.

 Keeps FreeRDP / RDPSession headers out of the Swift bridging header: sessions are
 handed to Swift as opaque objects.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class ComputerBookmark;

NS_ASSUME_NONNULL_BEGIN

@interface RDPAppBridge : NSObject

// A bookmark initialised with the default connection settings.
+ (ComputerBookmark *)defaultBookmark NS_SWIFT_NAME(defaultBookmark());

// An editable copy of `bookmark` that keeps its UUID.
+ (ComputerBookmark *)editableCopyOfBookmark:(ComputerBookmark *)bookmark
    NS_SWIFT_NAME(editableCopy(of:));

// A copy of `bookmark` with a new UUID.
+ (ComputerBookmark *)duplicateOfBookmark:(ComputerBookmark *)bookmark
    NS_SWIFT_NAME(duplicate(of:));

// Creates a session for `bookmark`, pushes its view onto `navigationController` and
// returns the (opaque) session object.
+ (NSObject *)startSessionWithBookmark:(ComputerBookmark *)bookmark
                  navigationController:(UINavigationController *)navigationController
    NS_SWIFT_NAME(startSession(with:navigationController:));

// Shows the view of an already running session again.
+ (void)resumeSession:(NSObject *)session
    navigationController:(UINavigationController *)navigationController
    NS_SWIFT_NAME(resumeSession(_:navigationController:));

+ (void)disconnectSession:(NSObject *)session NS_SWIFT_NAME(disconnectSession(_:));
+ (NSString *)nameOfSession:(NSObject *)session NS_SWIFT_NAME(nameOfSession(_:));
+ (BOOL)isSessionConnected:(NSObject *)session NS_SWIFT_NAME(isSessionConnected(_:));
+ (nullable ComputerBookmark *)bookmarkOfSession:(NSObject *)session
    NS_SWIFT_NAME(bookmarkOfSession(_:));
+ (nullable UIImage *)screenshotOfSession:(NSObject *)session
                                     size:(CGSize)size NS_SWIFT_NAME(screenshotOfSession(_:size:));

+ (NSString *)sessionDidDisconnectNotificationName
    NS_SWIFT_NAME(sessionDidDisconnectNotificationName());
+ (NSString *)sessionDidFailToConnectNotificationName
    NS_SWIFT_NAME(sessionDidFailToConnectNotificationName());

// Removes the cached server certificates. Returns NO on failure.
+ (BOOL)clearCertificateCache NS_SWIFT_NAME(clearCertificateCache());

+ (NSString *)freerdpVersion NS_SWIFT_NAME(freerdpVersion());

@end

NS_ASSUME_NONNULL_END
