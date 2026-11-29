/*
 Small Objective-C facade used by the SwiftUI user interface.

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

#import "RDPAppBridge.h"

#import <freerdp/freerdp.h>
#import <freerdp/settings.h>

#import "Bookmark.h"
#import "RDPSession.h"
#import "RDPSessionViewController.h"
#import "Reachability.h"
#import "TSXTypes.h"

@implementation RDPAppBridge

+ (ComputerBookmark *)defaultBookmark
{
	return [[[ComputerBookmark alloc] initWithBaseDefaultParameters] autorelease];
}

+ (ComputerBookmark *)editableCopyOfBookmark:(ComputerBookmark *)bookmark
{
	if ([[bookmark uuid] length] == 0)
		return [[bookmark copy] autorelease];
	return [[bookmark copyWithUUID] autorelease];
}

+ (ComputerBookmark *)duplicateOfBookmark:(ComputerBookmark *)bookmark
{
	return [[bookmark copy] autorelease];
}

+ (NSObject *)startSessionWithBookmark:(ComputerBookmark *)bookmark
                  navigationController:(UINavigationController *)navigationController
{
	NSString *host = [[bookmark params] StringForKey:@"hostname"];
	if ([host length] > 0)
		[bookmark setConntectedViaWLAN:[[Reachability reachabilityWithHostName:host]
		                                   currentReachabilityStatus] == ReachableViaWiFi];

	RDPSession *session = [[[RDPSession alloc] initWithBookmark:bookmark] autorelease];
	[self resumeSession:session navigationController:navigationController];
	return session;
}

+ (void)resumeSession:(NSObject *)session
    navigationController:(UINavigationController *)navigationController
{
	UIViewController *ctrl =
	    [[[RDPSessionViewController alloc] initWithNibName:@"RDPSessionView"
	                                                bundle:nil
	                                               session:(RDPSession *)session] autorelease];
	[ctrl setHidesBottomBarWhenPushed:YES];
	[navigationController pushViewController:ctrl animated:YES];
}

+ (void)disconnectSession:(NSObject *)session
{
	[(RDPSession *)session disconnect];
}

+ (NSString *)nameOfSession:(NSObject *)session
{
	NSString *name = [(RDPSession *)session sessionName];
	return name ? name : @"";
}

+ (BOOL)isSessionConnected:(NSObject *)session
{
	return ![(RDPSession *)session isSuspended];
}

+ (ComputerBookmark *)bookmarkOfSession:(NSObject *)session
{
	return [(RDPSession *)session bookmark];
}

+ (UIImage *)screenshotOfSession:(NSObject *)session size:(CGSize)size
{
	if (![(RDPSession *)session bitmapContext])
		return nil;
	return [(RDPSession *)session getScreenshotWithSize:size];
}

+ (NSString *)sessionDidDisconnectNotificationName
{
	return TSXSessionDidDisconnectNotification;
}

+ (NSString *)sessionDidFailToConnectNotificationName
{
	return TSXSessionDidFailToConnectNotification;
}

+ (BOOL)clearCertificateCache
{
	char *config = freerdp_settings_get_config_path();
	if (!config)
		return NO;

	BOOL cleared = YES;
	NSString *path =
	    [[NSString stringWithUTF8String:config] stringByAppendingPathComponent:@"server"];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if ([fileManager fileExistsAtPath:path] && ![fileManager removeItemAtPath:path error:nil])
		cleared = NO;

	free(config);
	return cleared;
}

+ (NSString *)freerdpVersion
{
	const char *version = freerdp_get_version_string();
	return version ? [NSString stringWithUTF8String:version] : @"";
}

@end
