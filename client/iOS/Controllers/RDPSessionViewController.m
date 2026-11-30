/*
 RDP Session View Controller

 Copyright 2013 Thincast Technologies GmbH, Author: Martin Fleisz

 This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
 If a copy of the MPL was not distributed with this file, You can obtain one at
 http://mozilla.org/MPL/2.0/.
 */

#import <QuartzCore/QuartzCore.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import "RDPSessionViewController.h"
#import "RDPSessionToolbar.h"
#import "RDPOverlayStyle.h"
#import "RDPKeyboard.h"
#import "Utils.h"
#import "Toast+UIView.h"
#import "ConnectionParams.h"
#import "iFreeRDP-Swift.h"
#include <winpr/input.h>

static char kConnectingHostKey;
static char kDesktopScalePrefKey;

// trackpad: smooth (high resolution) wheel and pinch-to-zoom state
static NSString *const kTrackpadPinchName = @"rdp.trackpadPinch";
static NSString *const kPointerPressName = @"rdp.pointerPress";
static NSString *const kTouchTapName = @"rdp.touchTap";
static NSString *const kTouchPanName = @"rdp.touchPan";
static const CGFloat kWheelUnitsPerPoint = 3.0f; // 120 units = one wheel notch
static CGPoint g_scroll_remainder;
static CGFloat g_pinch_remainder;
static CGFloat g_pinch_last_scale;
static BOOL g_pinch_ctrl_down;

// pointer lock: the system pointer is hidden everywhere (also at the screen edges) and the
// mouse / trackpad is read through GameController as relative movement
static BOOL g_pointer_locked;
static CGPoint g_locked_scroll_remainder;
// set once UIKit delivers scroll events while the pointer is locked: then GameController's
// (range limited) scroll values are not used at all
static BOOL g_uikit_scroll_while_locked;

// Tap-and-drag like a Windows touchpad: a quick tap is held back briefly; if the next press
// follows right away it becomes one press-and-drag instead of "click, then press".
static const NSTimeInterval kTapHoldDelay = 0.18;   // longer press = real press, send at once
static const NSTimeInterval kTapPendingDelay = 0.25; // wait this long for a follow-up press
static const CGFloat kTapMoveSlop = 6.0;            // moving this far while pressed = drag
static BOOL g_press_active;
static BOOL g_press_down_sent;
static BOOL g_tap_pending;
static BOOL g_second_press;
static CGFloat g_press_moved;

static BOOL RDPTapDragEnabled(void)
{
	return [[NSUserDefaults standardUserDefaults] boolForKey:@"ui.tap_drag"];
}

static NSString *const kWheelScrollName = @"rdp.wheelScroll";

static double RDPDefaultDouble(NSString *key, double fallback)
{
	id value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
	return value ? [value doubleValue] : fallback;
}

// one wheel notch in RDP units (120 = Windows standard), scaled by the wheel speed setting
static int RDPWheelNotch(void)
{
	return (int)MAX(15.0, MIN(255.0, 120.0 * RDPDefaultDouble(@"ui.wheel_speed", 1.0)));
}

static BOOL RDPPointerLockEnabled(void)
{
	return [[NSUserDefaults standardUserDefaults] boolForKey:@"ui.pointer_lock"];
}

// RDP wheel rotation is a 9 bit two's complement value (sign in PTR_FLAGS_WHEEL_NEGATIVE)
static int RDPWheelFlags(int base, int value)
{
	if (value < 0)
		return base | ((0x200 + value) & 0x1FF);
	return base | (value & 0xFF);
}

// three finger long press opens the session menu (instead of the classic toolbar)
static BOOL RDPMenuGestureEnabled(void)
{
	return [[NSUserDefaults standardUserDefaults] boolForKey:@"ui.menu_gesture"];
}

#define TOOLBAR_HEIGHT 44
#define KEYBOARD_CURSOR_MARGIN 44.0

@interface RDPSessionViewController (Private)
- (void)showSessionToolbar:(BOOL)show;
- (void)initGestureRecognizers;
- (void)suspendSession;
- (void)fitSessionViewToViewport;
- (void)centerSessionViewInViewport;
- (void)setKeyboardOverlap:(CGFloat)overlap;
- (CGRect)sessionViewportFrame;
- (void)installHingeInteraction;
- (BOOL)hasHinge;
- (BOOL)isHingeOpen;
- (void)showConnectingViewWithText:(NSString *)text;
- (void)hideConnectingView;
- (void)endBackgroundTask;
- (void)scheduleRemoteResize;
- (void)cancelRemoteResize;
- (void)sendRemoteResize;
- (CGPoint)remotePositionForSessionViewPosition:(CGPoint)position;
- (CGPoint)sessionViewPositionForRemotePosition:(CGPoint)position;
- (CGPoint)clampedSessionViewCursorPosition:(CGPoint)position;
- (NSDictionary *)eventDescriptorForMouseEvent:(int)event position:(CGPoint)position;
- (void)handleMouseMoveForPosition:(CGPoint)position;
- (CGPoint)currentCursorViewPosition;
- (void)moveCursorByViewportDelta:(CGPoint)delta;
- (void)moveCursorToSessionViewPosition:(CGPoint)position;
- (void)sendMouseButtonEvent:(int)event;
- (BOOL)isKeyboardActive;
- (BOOL)isLandscape;
- (CGFloat)advancedKeyboardHeight;
- (void)resetTextInput;
- (void)commitTextInput;
@end

// dummy text field
@interface RDPSessionTextField : UITextField
@end

@implementation RDPSessionTextField

- (void)deleteBackward
{
	// send backspace to remote session if dummy text field is empty.
	if ([[self text] length] == 0)
		[[RDPKeyboard getSharedRDPKeyboard] sendBackspaceKeyStroke];
	[super deleteBackward];
}

@end

@implementation RDPSessionViewController

#pragma mark class methods

- (id)initWithNibName:(NSString *)nibNameOrNil
               bundle:(NSBundle *)nibBundleOrNil
              session:(RDPSession *)session
{
	self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
	if (self)
	{
		_session = [session retain];
		[_session setDelegate:self];
		_session_initilized = NO;

		_advanced_keyboard_view = nil;
		_sent_text = [@"" retain];
		_last_session_viewport_size = CGSizeZero;

		_session_toolbar_visible = NO;

		_cursor_view_position = CGPointZero;
		_last_mouse_pan_location = CGPointZero;
		_has_cursor_view_position = NO;
		_has_user_moved_cursor = NO;
		_mouse_pan_active = NO;
		_long_press_active = NO;
		_mouse_drag_active = NO;
		_pointer_is_indirect = NO;
	}

	return self;
}

// Implement loadView to create a view hierarchy programmatically, without using a nib.
- (void)loadView
{
	// load default view and set background color and resizing mask
	[super loadView];

	// let pointer input pass through the session toolbar to the remote session
	object_setClass(_session_toolbar, [RDPSessionToolbar class]);
	[(RDPSessionToolbar *)_session_toolbar setPassthroughView:_session_scrollview];
	if (RDPSupportLiquidGlass() == NO)
	{
		// before ios 26, the gray background has been displayed in toolbar
		UIToolbarAppearance *appearance = [[[UIToolbarAppearance alloc] init] autorelease];

		// set transparent background
		[appearance configureWithTransparentBackground];
		[_session_toolbar setStandardAppearance:appearance];
		[_session_toolbar setCompactAppearance:appearance];
		[_session_toolbar setScrollEdgeAppearance:appearance];
		[_session_toolbar setCompactScrollEdgeAppearance:appearance];
	}

	// init keyboard toolbar
	_keyboard_toolbar = [[RDPKeyboardToolbarView alloc] initWithTarget:self];
	[_dummy_textfield setInputAccessoryView:_keyboard_toolbar];

	// the text field must not alter when typed
	[_dummy_textfield setAutocapitalizationType:UITextAutocapitalizationTypeNone];
	[_dummy_textfield setSpellCheckingType:UITextSpellCheckingTypeNo];
	[_dummy_textfield setSmartQuotesType:UITextSmartQuotesTypeNo];
	[_dummy_textfield setSmartDashesType:UITextSmartDashesTypeNo];
	[_dummy_textfield setSmartInsertDeleteType:UITextSmartInsertDeleteTypeNo];
	[_dummy_textfield addTarget:self
	                     action:@selector(textInputChanged:)
	           forControlEvents:UIControlEventEditingChanged];

	// the undo/redo/paste shortcuts of the iPad keyboard act on the hidden text field, not on
	// the remote session, so don't show them
	[[_dummy_textfield inputAssistantItem] setLeadingBarButtonGroups:@[]];
	[[_dummy_textfield inputAssistantItem] setTrailingBarButtonGroups:@[]];

	// init gesture recognizers
	[self initGestureRecognizers];

	// hide session toolbar
	[_session_toolbar
	    setFrame:CGRectMake(0.0, -TOOLBAR_HEIGHT, [[self view] bounds].size.width, TOOLBAR_HEIGHT)];
}

// Implement viewDidLoad to do additional setup after loading the view, typically from a nib.
- (void)viewDidLoad
{
	[super viewDidLoad];

	// shown around the session when it avoids the screen edges
	[[self view] setBackgroundColor:[UIColor blackColor]];
	// no white flash before the first frame arrives
	[_session_scrollview setBackgroundColor:[UIColor blackColor]];
	[_session_view setBackgroundColor:[UIColor blackColor]];

	[_session_scrollview setContentInsetAdjustmentBehavior:UIScrollViewContentInsetAdjustmentNever];
	[_session_scrollview setContentInset:UIEdgeInsetsZero];
	[_session_scrollview setScrollIndicatorInsets:UIEdgeInsetsZero];
	[_session_scrollview setShowsHorizontalScrollIndicator:NO];
	[_session_scrollview setShowsVerticalScrollIndicator:NO];
	[_session_scrollview setAlwaysBounceHorizontal:NO];
	[_session_scrollview setAlwaysBounceVertical:NO];
	[_session_scrollview setBounces:NO];

	[self installHingeInteraction];
}

- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];

	CGRect viewportFrame = [self sessionViewportFrame];
	[_session_scrollview setFrame:viewportFrame];

	CGSize viewportSize = [_session_scrollview bounds].size;
	if (!CGSizeEqualToSize(viewportSize, _last_session_viewport_size))
	{
		[self fitSessionViewToViewport];
		[self scheduleRemoteResize];
	}
	else
		[self centerSessionViewInViewport];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)interfaceOrientation
{
	return YES;
}

- (BOOL)prefersStatusBarHidden
{
	return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden
{
	return YES;
}

- (BOOL)prefersPointerLocked
{
	return RDPPointerLockEnabled() && [[GCMouse mice] count] > 0;
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures
{
	return UIRectEdgeAll;
}

- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation
{
	return UIStatusBarAnimationSlide;
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator
{
	[super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

	// the system keyboard changes its height with the orientation, so follow it
	[coordinator
	    animateAlongsideTransition:nil
	                    completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
		                    if (!_advanced_keyboard_view)
			                    return;
		                    CGRect frame = [_advanced_keyboard_view frame];
		                    frame.size.height = [self advancedKeyboardHeight];
		                    [_advanced_keyboard_view setFrame:frame];
		                    [_dummy_textfield reloadInputViews];
	                    }];
}

- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)fromInterfaceOrientation
{
	(void)fromInterfaceOrientation;
	[self centerSessionViewInViewport];
}

- (void)didReceiveMemoryWarning
{
	// Releases the view if it doesn't have a superview.
	[super didReceiveMemoryWarning];

	// Release any cached data, images, etc. that aren't in use.
}

- (void)viewDidUnload
{
	[super viewDidUnload];
	// Release any retained subviews of the main view.
	// e.g. self.myOutlet = nil;
}

- (void)viewWillAppear:(BOOL)animated
{
	[super viewWillAppear:animated];

	// remote screen always fit in device screen
	[self setNeedsStatusBarAppearanceUpdate];
	[[self navigationController] setNeedsStatusBarAppearanceUpdate];
	[[self navigationController] setNavigationBarHidden:YES animated:animated];
	if (@available(iOS 18.0, *))
		[[self tabBarController] setTabBarHidden:YES animated:animated];
	else
		[[[self tabBarController] tabBar] setHidden:YES];

	// if session is suspended - notify that we got a new bitmap context
	if ([_session isSuspended])
		[self sessionBitmapContextWillChange:_session];

	// init keyboard
	[[RDPKeyboard getSharedRDPKeyboard] initWithSession:_session delegate:self];
}

- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];

	[self setNeedsUpdateOfHomeIndicatorAutoHidden];
	[self setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
	[self setupPointerLock];
	[[self navigationController] setNeedsUpdateOfHomeIndicatorAutoHidden];
	[[self navigationController] setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
	[[self tabBarController] setNeedsUpdateOfHomeIndicatorAutoHidden];
	[[self tabBarController] setNeedsUpdateOfScreenEdgesDeferringSystemGestures];

	if (!_session_initilized)
	{
		if ([_session isSuspended])
		{
			[_session resume];
			[self sessionBitmapContextDidChange:_session];
			[self scheduleRemoteResize];
		}
		else
			[_session connect];

		_session_initilized = YES;
	}
}

- (void)viewWillDisappear:(BOOL)animated
{
	[super viewWillDisappear:animated];
	if (_mouse_drag_active)
		[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(NO)];
	_mouse_drag_active = NO;
	_mouse_pan_active = NO;
	_long_press_active = NO;

	[[self navigationController] setNeedsStatusBarAppearanceUpdate];
	[[self navigationController] setNavigationBarHidden:NO animated:animated];
	if (@available(iOS 18.0, *))
		[[self tabBarController] setTabBarHidden:NO animated:animated];
	else
		[[[self tabBarController] tabBar] setHidden:NO];

	// reset all modifier keys on rdp keyboard
	[[RDPKeyboard getSharedRDPKeyboard] reset];
	[self detachMice];
	[_session_view stopKeyRepeat];
	[NSObject cancelPreviousPerformRequestsWithTarget:self
	                                         selector:@selector(flushPendingTap)
	                                           object:nil];
	[NSObject cancelPreviousPerformRequestsWithTarget:self
	                                         selector:@selector(primaryHoldTimeout)
	                                           object:nil];
	g_tap_pending = g_press_active = g_press_down_sent = g_second_press = NO;

	// hide toolbar and keyboard
	[self showSessionToolbar:NO];
	[_dummy_textfield resignFirstResponder];
}

- (void)dealloc
{
	// remove any observers
	[[NSNotificationCenter defaultCenter] removeObserver:self];

	// the session lives on longer so set the delegate to nil
	[_session setDelegate:nil];

	[_advanced_keyboard_view release];
	[_keyboard_toolbar release];
	[_sent_text release];
	[_session release];
	[super dealloc];
}

#pragma mark -
#pragma mark ScrollView delegate methods

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView
{
	return _session_view;
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView
{
	[self centerSessionViewInViewport];
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView
                       withView:(UIView *)view
                        atScale:(CGFloat)scale
{
	NSLog(@"New zoom scale: %f", scale);
	[self centerSessionViewInViewport];
	[_session_view setNeedsDisplayInRemoteRect:[_session_view bounds]];
}

#pragma mark -
#pragma mark TextField delegate methods
- (BOOL)textFieldShouldBeginEditing:(UITextField *)textField
{
	return YES;
}

- (BOOL)textFieldShouldEndEditing:(UITextField *)textField
{
	[self destroyAdvancedKeyboard];
	return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)textField
{
	[self commitTextInput];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
	[self commitTextInput];
	[[RDPKeyboard getSharedRDPKeyboard] sendEnterKeyStroke];

	// turn off default action
	return NO;
}

// sends what changed in the text field since the last time
- (void)textInputChanged:(UITextField *)textField
{
	// send marked text (chinese, japanese) only once committed, sending every change
	// arrives out of order on the server
	if ([textField markedTextRange] != nil)
		return;

	// a letter typed with a toolbar modifier is a shortcut (e.g. ctrl+a). read it before
	// sending, which releases the modifiers
	RDPKeyboard *keyboard = [RDPKeyboard getSharedRDPKeyboard];
	BOOL modifierPressed = [keyboard ctrlPressed] || [keyboard altPressed] ||
	                       [keyboard winPressed] || [keyboard altGrPressed];

	NSString *text = [textField text] != nil ? [textField text] : @"";
	NSUInteger length = MIN([text length], [_sent_text length]);
	NSUInteger common = 0;

	while (common < length)
	{
		if ([text characterAtIndex:common] != [_sent_text characterAtIndex:common])
		{
			break;
		}
		common++;
	}

	// don't split a multi code point character (e.g. emoji)
	if (common < [_sent_text length])
		common = MIN(common, [_sent_text rangeOfComposedCharacterSequenceAtIndex:common].location);
	if (common < [text length])
		common = MIN(common, [text rangeOfComposedCharacterSequenceAtIndex:common].location);

	for (NSUInteger i = common; i < [_sent_text length];)
	{
		NSRange range = [_sent_text rangeOfComposedCharacterSequenceAtIndex:i];
		[keyboard sendBackspaceKeyStroke];
		i = NSMaxRange(range);
	}

	for (NSUInteger i = common; i < [text length]; i++)
	{
		[keyboard sendUnicode:[text characterAtIndex:i]];
	}

	BOOL isLastCharLetter = NO;
	if ([text length] > 0)
	{
		isLastCharLetter = [[NSCharacterSet letterCharacterSet]
		    characterIsMember:[text characterAtIndex:[text length] - 1]];
	}

	// some keyboard (korean) composes with the letters before the cursor
	// keep it
	if (modifierPressed || !isLastCharLetter)
	{
		[self resetTextInput];
	}
	else
	{
		[_sent_text release];
		_sent_text = [text copy];
	}
}

#pragma mark -
#pragma mark AdvancedKeyboardDelegate functions
- (void)advancedKeyPressedVKey:(NSInteger)key
{
	[self commitTextInput];
	[[RDPKeyboard getSharedRDPKeyboard] sendVirtualKeyCode:key];
}

#pragma mark - RDP keyboard handler

- (void)modifiersChangedForKeyboard:(RDPKeyboard *)keyboard
{
	[_keyboard_toolbar updateModifiersWithKeyboard:keyboard];
}

#pragma mark -
#pragma mark RDPSessionDelegate functions

- (void)session:(RDPSession *)session didFailToConnect:(int)reason
{
	[self hideConnectingView];

	// the server rejected saved credentials: forget them so the next attempt asks again
	if ([session lastErrorIsAuthenticationFailure])
		[RDPCredentialVault forgetLastUsed];
	else
		[RDPCredentialVault setLastUsedKey:nil];

	// return to bookmark list
	[[self navigationController] popViewControllerAnimated:YES];
}

- (void)sessionWillConnect:(RDPSession *)session
{
	[self showConnectingViewWithText:NSLocalizedString(@"連線中…", nil)];
}

- (void)sessionWillReconnect:(RDPSession *)session
{
	(void)session;
	[self showConnectingViewWithText:NSLocalizedString(@"重新連線中…", nil)];
}

- (void)sessionDidReconnect:(RDPSession *)session
{
	(void)session;
	[self hideConnectingView];
}

- (void)sessionDidActivateDisplayControl:(RDPSession *)session
{
	(void)session;
	// a request made before the (re)connected channel was ready got dropped
	_requested_remote_size = CGSizeZero;
	[self scheduleRemoteResize];
}

- (void)sessionDidConnect:(RDPSession *)session
{
	// register keyboard notification handlers
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(keyboardWillShow:)
	                                             name:UIKeyboardWillShowNotification
	                                           object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(keyboardWillHide:)
	                                             name:UIKeyboardWillHideNotification
	                                           object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(keyboardDidHide:)
	                                             name:UIKeyboardDidHideNotification
	                                           object:nil];

	// register hardware keyboard connection handlers (for ipad magic keyboard)
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(hardwareKeyboardChanged:)
	                                             name:GCKeyboardDidConnectNotification
	                                           object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(hardwareKeyboardChanged:)
	                                             name:GCKeyboardDidDisconnectNotification
	                                           object:nil];
	[self hardwareKeyboardChanged:nil];

	// another app may have changed the clipboard while this one was inactive
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(localClipboardChanged:)
	                                             name:UIApplicationDidBecomeActiveNotification
	                                           object:nil];
	[self localClipboardChanged:nil];

	// ios can suspends the app soon after it switched to the background and may then take its
	// socket away
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(applicationDidEnterBackground:)
	                                             name:UIApplicationDidEnterBackgroundNotification
	                                           object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(applicationWillEnterForeground:)
	                                             name:UIApplicationWillEnterForegroundNotification
	                                           object:nil];

	// keep "connecting" up until the first desktop frame is drawn (see needsRedrawInRect),
	// but never forever
	[self performSelector:@selector(hideConnectingView) withObject:nil afterDelay:10.0];

	// not on every bitmap change: with dynamic resolution that happens whenever the view resizes
	[_session setToolbarVisible:!RDPMenuGestureEnabled()];
	[self showSessionToolbar:[_session toolbarVisible]];

	// check if session settings changed ...
	// The 2nd width check is to ignore changes in resolution settings due to the RDVH display bug
	// (refer to RDPSEssion.m for more details)
	ConnectionParams *orig_params = [session params];
	rdpSettings *sess_params = [session getSessionParams];
	const UINT32 width = freerdp_settings_get_uint32(sess_params, FreeRDP_DesktopWidth);
	const UINT32 height = freerdp_settings_get_uint32(sess_params, FreeRDP_DesktopHeight);
	const UINT32 depth = freerdp_settings_get_uint32(sess_params, FreeRDP_ColorDepth);

	if (([orig_params intForKey:@"width"] != width &&
	     [orig_params intForKey:@"width"] != (width + 1ul)) ||
	    [orig_params intForKey:@"height"] != height || [orig_params intForKey:@"colors"] != depth)
	{
		// display notification that the session params have been changed by the server
		NSString *message =
		    [NSString stringWithFormat:NSLocalizedString(
		                                   @"The server changed the screen settings to %dx%dx%d",
		                                   @"Screen settings not supported message with width, "
		                                   @"height and colors parameter"),
		                               width, height, depth];
		[[self view] makeToast:message duration:ToastDurationNormal position:@"bottom"];
	}
}

- (void)sessionWillDisconnect:(RDPSession *)session
{
}

- (void)sessionDidDisconnect:(RDPSession *)session
{
	[self hideConnectingView];
	[self endBackgroundTask];
	[self cancelRemoteResize];

	// return to bookmark list
	[[self navigationController] popViewControllerAnimated:YES];
}

- (void)sessionBitmapContextWillChange:(RDPSession *)session
{
	[_session_view prepareForBitmapContextChange];

	// calc new view frame
	rdpSettings *sess_params = [session getSessionParams];
	CGRect view_rect =
	    CGRectMake(0, 0, freerdp_settings_get_uint32(sess_params, FreeRDP_DesktopWidth),
	               freerdp_settings_get_uint32(sess_params, FreeRDP_DesktopHeight));

	// set session view to its native (remote) size and update content size
	[_session_scrollview setZoomScale:1.0];
	[_session_view setFrame:view_rect];
	[_session_scrollview setContentSize:view_rect.size];
	_has_cursor_view_position = NO;
	_has_user_moved_cursor = NO;
	_last_session_viewport_size = CGSizeZero;
	_requested_remote_size = CGSizeZero;
	[self fitSessionViewToViewport];
}

- (void)sessionBitmapContextDidChange:(RDPSession *)session
{
	// associate view with session
	[_session_view setSession:session];
	[_session_view setDefaultRemoteCursor];
	if (!_has_cursor_view_position)
		(void)[self currentCursorViewPosition];

	// Upload the new desktop once; subsequent EndPaint callbacks update only dirty regions.
	[_session_view setNeedsDisplayInRemoteRect:[_session_view bounds]];
}

- (void)session:(RDPSession *)session needsRedrawInRect:(CGRect)rect
{
	[_session_view setNeedsDisplayInRemoteRect:rect];

	// first frame of the desktop: drop the connecting card
	if (objc_getAssociatedObject(self, &kConnectingHostKey))
		[self hideConnectingView];
}

- (void)session:(RDPSession *)session didSetRemoteCursor:(RDPCursor *)cursor
{
	(void)session;
	[_session_view setRemoteCursor:cursor];

	if (!_has_user_moved_cursor &&
	    (!_has_cursor_view_position || CGPointEqualToPoint(_cursor_view_position, CGPointZero)))
	{
		_has_cursor_view_position = NO;
		(void)[self currentCursorViewPosition];
	}
}

- (void)session:(RDPSession *)session didMoveRemoteCursor:(CGPoint)position
{
	(void)session;
	if (_mouse_pan_active || _long_press_active)
		return;
	CGPoint viewPosition = [self sessionViewPositionForRemotePosition:position];
	if (!_has_user_moved_cursor && CGPointEqualToPoint(position, CGPointZero) &&
	    _has_cursor_view_position && !CGPointEqualToPoint(_cursor_view_position, CGPointZero))
		return;

	_cursor_view_position = viewPosition;
	_has_cursor_view_position = YES;
	[_session_view setRemoteCursorPosition:viewPosition];
}

- (void)sessionDidHideRemoteCursor:(RDPSession *)session
{
	(void)session;
	[_session_view hideRemoteCursor];
}

- (void)sessionDidSetDefaultRemoteCursor:(RDPSession *)session
{
	(void)session;
	[_session_view setDefaultRemoteCursor];
}

- (void)session:(RDPSession *)session didChangeRemoteClipboardText:(NSString *)text
{
	(void)session;
	UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
	[pasteboard setString:text];

	// don't announce the server's own text back to it
	_pasteboard_change_count = [pasteboard changeCount];
}

- (void)session:(RDPSession *)session requestsClipboardTextWithParams:(NSMutableDictionary *)params
{
	(void)session;
	NSString *text = [[UIPasteboard generalPasteboard] string];
	if (text)
		[params setObject:text forKey:@"text"];
}

- (void)session:(RDPSession *)session requestsAuthenticationWithParams:(NSMutableDictionary *)params
{
	NSString *vaultKey = [params objectForKey:@"vaultKey"];
	BOOL isPin = [[params objectForKey:@"isPin"] boolValue];
	BOOL hasSaved = vaultKey && [RDPCredentialVault hasCredentialsForKey:vaultKey];
	__block RDPSessionViewController *blockSelf = self; // MRC: do not retain

	void (^finish)(BOOL) = [[^(BOOL ok) {
		[params setValue:[NSNumber numberWithBool:ok] forKey:@"result"];
		[[session uiRequestCompleted] signal];
	} copy] autorelease];

	void (^showPrompt)(void) = [[^{
		[RDPModernUI
		    presentCredentialsPromptFrom:blockSelf
		                            host:[params valueForKey:@"hostname"]
		                        username:[params valueForKey:@"username"]
		                        password:[params valueForKey:@"password"]
		                          domain:[params valueForKey:@"domain"]
		                           isPin:isPin
		                     canRemember:(vaultKey != nil)
		                        remember:YES
		                      completion:^(BOOL ok, NSString *username, NSString *password,
		                                   NSString *domain, BOOL remember) {
			                      if (ok)
			                      {
				                      [params setValue:username forKey:@"username"];
				                      [params setValue:password forKey:@"password"];
				                      [params setValue:domain forKey:@"domain"];

				                      [RDPCredentialVault setLastUsedKey:nil];
				                      if (vaultKey && remember &&
				                          [RDPCredentialVault saveUsername:username
				                                                  password:password
				                                                    domain:domain
				                                                    forKey:vaultKey])
					                      [RDPCredentialVault setLastUsedKey:vaultKey];
				                      else if (vaultKey && !remember)
					                      [RDPCredentialVault deleteCredentialsForKey:vaultKey];
			                      }
			                      finish(ok);
		                      }];
	} copy] autorelease];

	if (!hasSaved)
	{
		showPrompt();
		return;
	}

	NSString *reason = [NSString stringWithFormat:NSLocalizedString(@"登入 %@", nil),
	                                               [params valueForKey:@"hostname"]];
	[RDPCredentialVault loadCredentialsForKey:vaultKey
	                                   reason:reason
	                               completion:^(NSDictionary *creds) {
		                               if (!creds)
		                               {
			                               // cancelled or failed: fall back to typing them in
			                               showPrompt();
			                               return;
		                               }
		                               NSString *u = [creds objectForKey:@"username"];
		                               NSString *p = [creds objectForKey:@"password"];
		                               NSString *d = [creds objectForKey:@"domain"];
		                               [params setValue:(u ? u : @"") forKey:@"username"];
		                               [params setValue:(p ? p : @"") forKey:@"password"];
		                               [params setValue:(d ? d : @"") forKey:@"domain"];
		                               [RDPCredentialVault setLastUsedKey:vaultKey];
		                               finish(YES);
	                               }];
}

- (void)session:(RDPSession *)session verifyCertificateWithParams:(NSMutableDictionary *)params
{
	NSString *message = [NSString
	    stringWithFormat:@"%@\n\n%@ %@",
	                     NSLocalizedString(@"The identity of the remote computer cannot be "
	                                       @"verified. Do you want to connect anyway?",
	                                       @"Verify certificate view message"),
	                     NSLocalizedString(@"Issuer:", @"Verify certificate view issuer label"),
	                     [params valueForKey:@"issuer"]];
	UIAlertController *alert =
	    [UIAlertController alertControllerWithTitle:nil
	                                        message:message
	                                 preferredStyle:UIAlertControllerStyleAlert];

	[alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"No", @"No Button")
	                                          style:UIAlertActionStyleCancel
	                                        handler:^(UIAlertAction *action) {
		                                        [params setValue:[NSNumber numberWithBool:NO]
		                                                  forKey:@"result"];
		                                        [[session uiRequestCompleted] signal];
	                                        }]];

	[alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Yes", @"Yes Button")
	                                          style:UIAlertActionStyleDefault
	                                        handler:^(UIAlertAction *action) {
		                                        [params setValue:[NSNumber numberWithBool:YES]
		                                                  forKey:@"result"];
		                                        [[session uiRequestCompleted] signal];
	                                        }]];

	[self presentViewController:alert animated:YES completion:nil];
}

- (CGSize)sizeForFitScreenForSession:(RDPSession *)session
{
	// set remote resolution that matches the on-screen viewport.
	CGSize size = [self sessionViewportFrame].size;
	// not the main screen: the scene can move between displays (iphone duo, external display)
	UIScreen *screen = [[[[self view] window] windowScene] screen];
	CGFloat scale = screen ? [screen nativeScale] : [[self traitCollection] displayScale];
	if (scale <= 0.0f)
		scale = 1.0f;

	// 'Automatic (75%/50%)': a smaller remote desktop drawn scaled up, so its text looks larger
	scale *= FitScreenScale([[session params] intForKey:@"screen_resolution_type"]);

	size.width = ceilf(size.width * scale);
	size.height = ceilf(size.height * scale);

	CGFloat maxDimension = MAX(size.width, size.height);
	if (maxDimension > 4096.0f)
	{
		CGFloat downscale = 4096.0f / maxDimension;
		size.width = floorf(size.width * downscale);
		size.height = floorf(size.height * downscale);
	}

	size.width = (UINT32)MAX(200.0f, size.width) & ~1u;
	size.height = (UINT32)MAX(200.0f, size.height) & ~1u;

	return size;
}

#pragma mark - Keyboard Toolbar Handlers

- (void)showAdvancedKeyboardAnimated
{
	// already advanced keyboard activated
	if (_advanced_keyboard_view)
		return;

	CGRect rect = CGRectMake(0, 0, [[self view] bounds].size.width, [self advancedKeyboardHeight]);
	_advanced_keyboard_view = [[AdvancedKeyboardView alloc] initWithFrame:rect delegate:self];

	[_dummy_textfield setInputView:_advanced_keyboard_view];
	[_dummy_textfield reloadInputViews];
	[_keyboard_toolbar setExtendedKeyboardActive:YES];
}

- (void)destroyAdvancedKeyboard
{
	// advanced keyboard not activated
	if (!_advanced_keyboard_view)
		return;

	[_dummy_textfield setInputView:nil];
	[_advanced_keyboard_view autorelease];
	_advanced_keyboard_view = nil;
	[_keyboard_toolbar setExtendedKeyboardActive:NO];
}

// toggle advanced keyboard (not keyboard)
- (IBAction)toggleKeyboardWhenOtherVisible:(id)sender
{
	if (!_advanced_keyboard_view)
	{
		// show advanced keyboard
		[self showAdvancedKeyboardAnimated];
	}
	else
	{
		// close advanced keyboard
		[self destroyAdvancedKeyboard];
		[_dummy_textfield reloadInputViews];
	}
}

- (IBAction)toggleWinKey:(id)sender
{
	[[RDPKeyboard getSharedRDPKeyboard] toggleWinKey];
}

- (IBAction)toggleShiftKey:(id)sender
{
	[[RDPKeyboard getSharedRDPKeyboard] toggleShiftKey];
}

- (IBAction)toggleCtrlKey:(id)sender
{
	[[RDPKeyboard getSharedRDPKeyboard] toggleCtrlKey];
}

- (IBAction)toggleAltKey:(id)sender
{
	[[RDPKeyboard getSharedRDPKeyboard] toggleAltKey];
}

- (IBAction)toggleAltGrKey:(id)sender
{
	[[RDPKeyboard getSharedRDPKeyboard] toggleAltGrKey];
}

- (IBAction)pressEscKey:(id)sender
{
	[self commitTextInput];
	[[RDPKeyboard getSharedRDPKeyboard] sendEscapeKeyStroke];
}

- (IBAction)pressDeleteKey:(id)sender
{
	[self commitTextInput];
	[[RDPKeyboard getSharedRDPKeyboard] sendDeleteKeyStroke];
}

- (IBAction)pressTabKey:(id)sender
{
	[self commitTextInput];
	[[RDPKeyboard getSharedRDPKeyboard] sendTabKeyStroke];
}

#pragma mark -
#pragma mark event handlers

- (IBAction)switchSession:(id)sender
{
	[self suspendSession];
}

- (IBAction)toggleKeyboard:(id)sender
{
	if (![self isKeyboardActive])
		[_dummy_textfield becomeFirstResponder];
	else
		[_dummy_textfield resignFirstResponder];
}

- (IBAction)disconnectSession:(id)sender
{
	[_session disconnect];
}

- (IBAction)cancelButtonPressed:(id)sender
{
	[_session disconnect];
}

#pragma mark -
#pragma mark iOS Keyboard Notification Handlers

- (void)keyboardWillShow:(NSNotification *)notification
{
	// remember the system keyboard's height (to show advanced keyboard view)
	if (!_advanced_keyboard_view)
	{
		CGRect frame =
		    [[[notification userInfo] objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
		CGFloat height = frame.size.height - [_keyboard_toolbar bounds].size.height;

		// 100.0 is heuristic value.
		if (height >= 100.0)
		{
			if ([self isLandscape])
				_keyboard_height_landscape = height;
			else
				_keyboard_height_portrait = height;
		}
	}

	[self centerSessionViewInViewport];

	// get covered area (keyboard)
	CGRect keyboardFrame =
	    [[[notification userInfo] objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
	keyboardFrame = [[self view] convertRect:keyboardFrame fromView:nil];

	CGRect coveredArea = CGRectIntersection([_session_scrollview frame], keyboardFrame);

	[self setKeyboardOverlap:CGRectGetHeight(coveredArea)];
}

- (void)keyboardWillHide:(NSNotification *)notification
{
	(void)notification;
	[self centerSessionViewInViewport];
	[self setKeyboardOverlap:0.0];
}

- (void)keyboardDidHide:(NSNotification *)notification
{
	// release adanced keyboard view
	if (![self isKeyboardActive])
		[self destroyAdvancedKeyboard];

	// resume capturing the hardware keyboard once the on-screen keyboard is gone
	if (![self isKeyboardActive] && [_session_view hardwareKeyboardActive])
		[_session_view becomeFirstResponder];
}

- (void)hardwareKeyboardChanged:(NSNotification *)notification
{
	BOOL connected = (GCKeyboard.coalescedKeyboard != nil);
	[_session_view setHardwareKeyboardActive:connected];

	if (connected && ![self isKeyboardActive])
		[_session_view becomeFirstResponder];
	else if (!connected)
		[_session_view resignFirstResponder];
}

- (void)localClipboardChanged:(NSNotification *)notification
{
	// hasStrings does not show the paste permission alert, unlike reading the string
	UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
	if ([pasteboard changeCount] == _pasteboard_change_count)
		return;

	_pasteboard_change_count = [pasteboard changeCount];
	[_session sendClipboardHasText:[pasteboard hasStrings]];
}

- (void)applicationDidEnterBackground:(NSNotification *)notification
{
	// keeps the connection alive for a short visit to another app
	// after a longer one the session will reconnect
	[self endBackgroundTask];
	_background_task =
	    [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{
		    [self endBackgroundTask];
	    }];

	// ios lays the window out in other orientations for the app switcher snapshots
	[self cancelRemoteResize];
}

- (void)applicationWillEnterForeground:(NSNotification *)notification
{
	[self endBackgroundTask];

	// the device may have been rotated while the app was in the background
	[self scheduleRemoteResize];
}

#pragma mark -
#pragma mark Gesture handlers

- (void)handleSingleTap:(UITapGestureRecognizer *)gesture
{
	if (_pointer_is_indirect)
		[self moveCursorToSessionViewPosition:[gesture locationInView:_session_view]];
	[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(YES)];
	[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(NO)];
}

- (void)handleSecondaryTap:(UITapGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		return;
	[self moveCursorToSessionViewPosition:[gesture locationInView:_session_view]];
	[self sendMouseButtonEvent:GetRightMouseButtonClickEvent(YES)];
	[self sendMouseButtonEvent:GetRightMouseButtonClickEvent(NO)];
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture
{
	if ([gesture state] == UIGestureRecognizerStateBegan)
	{
		_long_press_active = YES;
		_mouse_drag_active = NO;
	}
	else if ([gesture state] == UIGestureRecognizerStateEnded ||
	         [gesture state] == UIGestureRecognizerStateCancelled ||
	         [gesture state] == UIGestureRecognizerStateFailed)
	{
		if (_mouse_drag_active)
			[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(NO)];
		else if ([gesture state] == UIGestureRecognizerStateEnded)
		{
			[self sendMouseButtonEvent:GetRightMouseButtonClickEvent(YES)];
			[self sendMouseButtonEvent:GetRightMouseButtonClickEvent(NO)];
		}

		_mouse_drag_active = NO;
		_long_press_active = NO;
	}
}

- (void)handleMousePan:(UIPanGestureRecognizer *)gesture
{
	// A mouse/trackpad drag holds a button down, so move the cursor absolutely and
	// keep the left button pressed for the duration of the drag.
	if (_pointer_is_indirect)
	{
		[self moveCursorToSessionViewPosition:[gesture locationInView:_session_view]];

		if ([gesture state] == UIGestureRecognizerStateBegan)
		{
			[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(YES)];
			_mouse_drag_active = YES;
		}
		else if ([gesture state] == UIGestureRecognizerStateEnded ||
		         [gesture state] == UIGestureRecognizerStateCancelled ||
		         [gesture state] == UIGestureRecognizerStateFailed)
		{
			if (_mouse_drag_active)
				[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(NO)];
			_mouse_drag_active = NO;
		}
		return;
	}

	CGPoint location = [gesture locationInView:_session_scrollview];

	if ([gesture state] == UIGestureRecognizerStateBegan)
	{
		_mouse_pan_active = YES;
		_last_mouse_pan_location = location;
		if (_long_press_active && !_mouse_drag_active)
		{
			[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(YES)];
			_mouse_drag_active = YES;
		}
	}
	else if ([gesture state] == UIGestureRecognizerStateChanged)
	{
		if (_long_press_active && !_mouse_drag_active)
		{
			[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(YES)];
			_mouse_drag_active = YES;
		}

		CGPoint delta = CGPointMake(location.x - _last_mouse_pan_location.x,
		                            location.y - _last_mouse_pan_location.y);
		[self moveCursorByViewportDelta:delta];
		_last_mouse_pan_location = location;
	}
	else if ([gesture state] == UIGestureRecognizerStateEnded ||
	         [gesture state] == UIGestureRecognizerStateCancelled ||
	         [gesture state] == UIGestureRecognizerStateFailed)
	{
		_mouse_pan_active = NO;
	}
}

- (void)handlePointerPress:(UILongPressGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		return;

	// right, middle and side buttons have their own recognizers
	if (([gesture buttonMask] & ~UIEventButtonMaskPrimary) && !_mouse_drag_active)
		return;

	[self moveCursorToSessionViewPosition:[gesture locationInView:_session_view]];

	switch ([gesture state])
	{
		case UIGestureRecognizerStateBegan:
			_has_user_moved_cursor = YES;
			_pointer_press_last_location = [gesture locationInView:_session_view];
			[self primaryButtonDown];
			_mouse_drag_active = YES;
			break;
		case UIGestureRecognizerStateChanged:
		{
			CGPoint location = [gesture locationInView:_session_view];
			[self primaryButtonMoved:hypot(location.x - _pointer_press_last_location.x,
			                               location.y - _pointer_press_last_location.y)];
			_pointer_press_last_location = location;
			break;
		}
		case UIGestureRecognizerStateEnded:
		case UIGestureRecognizerStateCancelled:
		case UIGestureRecognizerStateFailed:
			if (_mouse_drag_active)
				[self primaryButtonUp];
			_mouse_drag_active = NO;
			break;
		default:
			break;
	}
}

- (void)handleHover:(UIHoverGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		return;
	if ([gesture state] != UIGestureRecognizerStateBegan &&
	    [gesture state] != UIGestureRecognizerStateChanged)
		return;

	[self moveCursorToSessionViewPosition:[gesture locationInView:_session_view]];
}

- (void)handleDoubleLongPress:(UILongPressGestureRecognizer *)gesture
{
	// this point is mapped against the scroll view because we want to have relative movement to the
	// screen/scrollview
	CGPoint pos = [gesture locationInView:_session_scrollview];
	CGPoint session_view_pos = [self currentCursorViewPosition];

	if ([gesture state] == UIGestureRecognizerStateBegan)
		_prev_long_press_position = pos;
	else if ([gesture state] == UIGestureRecognizerStateChanged)
	{
		int delta = _prev_long_press_position.y - pos.y;

		if (delta > GetScrollGestureDelta())
		{
			[_session sendInputEvent:[self eventDescriptorForMouseEvent:GetMouseWheelEvent(YES)
			                                                   position:session_view_pos]];
			_prev_long_press_position = pos;
		}
		else if (delta < -GetScrollGestureDelta())
		{
			[_session sendInputEvent:[self eventDescriptorForMouseEvent:GetMouseWheelEvent(NO)
			                                                   position:session_view_pos]];
			_prev_long_press_position = pos;
		}
	}
}

- (void)handleScroll:(UIPanGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		g_uikit_scroll_while_locked = YES;
	if ([gesture state] == UIGestureRecognizerStateBegan)
		g_scroll_remainder = CGPointZero;
	if ([gesture state] != UIGestureRecognizerStateBegan &&
	    [gesture state] != UIGestureRecognizerStateChanged)
		return;

	CGPoint translation = [gesture translationInView:_session_view];
	[gesture setTranslation:CGPointZero inView:_session_view];
	[self showInputDebug:[NSString stringWithFormat:@"scroll (UIKit) x=%.1f y=%.1f", translation.x,
	                                                translation.y]];

	// same direction convention as before: moving down/right scrolls towards the end
	CGFloat direction =
	    [[NSUserDefaults standardUserDefaults] boolForKey:@"ui.invert_trackpad"] ? 1.0f : -1.0f;
	CGFloat speed = RDPDefaultDouble(@"ui.wheel_speed", 1.0);
	g_scroll_remainder.y += -translation.y * kWheelUnitsPerPoint * direction * speed;
	g_scroll_remainder.x += translation.x * kWheelUnitsPerPoint * direction * speed;

	CGPoint position = [self currentCursorViewPosition];
	int vertical = (int)MAX(-255.0f, MIN(255.0f, g_scroll_remainder.y));
	int horizontal = (int)MAX(-255.0f, MIN(255.0f, g_scroll_remainder.x));

	// ignore the small sideways drift of a vertical scroll (and vice versa)
	if (abs(vertical) > 2 * abs(horizontal))
	{
		horizontal = 0;
		g_scroll_remainder.x = 0;
	}
	else if (abs(horizontal) > 2 * abs(vertical))
	{
		vertical = 0;
		g_scroll_remainder.y = 0;
	}

	if (vertical != 0)
	{
		[_session sendInputEvent:[self eventDescriptorForMouseEvent:RDPWheelFlags(PTR_FLAGS_WHEEL,
		                                                                          vertical)
		                                                   position:position]];
		g_scroll_remainder.y -= vertical;
	}
	if (horizontal != 0)
	{
		[_session
		    sendInputEvent:[self eventDescriptorForMouseEvent:RDPWheelFlags(PTR_FLAGS_HWHEEL,
		                                                                    horizontal)
		                                             position:position]];
		g_scroll_remainder.x -= horizontal;
	}
}

#pragma mark - Primary button (tap and drag)

- (void)primaryButtonDown
{
	[self showInputDebug:[NSString stringWithFormat:@"button DOWN (%@)%@",
	                                                g_pointer_locked ? @"GC" : @"UIKit",
	                                                g_tap_pending ? @" after tap" : @""]];
	g_press_active = YES;
	g_press_down_sent = NO;
	g_press_moved = 0;

	if (g_tap_pending)
	{
		// second press right after a tap: no click for the tap, this press decides
		[NSObject cancelPreviousPerformRequestsWithTarget:self
		                                         selector:@selector(flushPendingTap)
		                                           object:nil];
		g_tap_pending = NO;
		g_second_press = YES;
	}
	else
		g_second_press = NO;

	if (!RDPTapDragEnabled())
	{
		[self sendPrimaryPress];
		return;
	}
	[self performSelector:@selector(primaryHoldTimeout) withObject:nil afterDelay:kTapHoldDelay];
}

- (void)sendPrimaryPress
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self
	                                         selector:@selector(primaryHoldTimeout)
	                                           object:nil];
	if (g_press_down_sent)
		return;
	g_press_down_sent = YES;
	[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(YES)];
}

- (void)primaryHoldTimeout
{
	if (g_press_active)
		[self sendPrimaryPress];
}

- (void)primaryButtonMoved:(CGFloat)distance
{
	if (!g_press_active || g_press_down_sent)
		return;
	g_press_moved += distance;
	if (g_press_moved > kTapMoveSlop)
	{
		[self showInputDebug:@"moved while pressed -> drag"];
		[self sendPrimaryPress];
	}
}

- (void)primaryButtonUp
{
	[self showInputDebug:[NSString stringWithFormat:@"button UP (%@) sent=%d moved=%.0f",
	                                                g_pointer_locked ? @"GC" : @"UIKit",
	                                                g_press_down_sent, g_press_moved]];
	if (!g_press_active)
		return;
	g_press_active = NO;
	[NSObject cancelPreviousPerformRequestsWithTarget:self
	                                         selector:@selector(primaryHoldTimeout)
	                                           object:nil];

	if (g_press_down_sent)
	{
		g_press_down_sent = NO;
		g_second_press = NO;
		[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(NO)];
		return;
	}

	if (g_second_press)
	{
		// two quick taps: a double click
		g_second_press = NO;
		[self sendPrimaryClick];
		[self sendPrimaryClick];
		return;
	}

	// a quick tap: wait whether a press follows (tap and drag)
	g_tap_pending = YES;
	[self performSelector:@selector(flushPendingTap) withObject:nil afterDelay:kTapPendingDelay];
}

- (void)flushPendingTap
{
	if (!g_tap_pending)
		return;
	[self showInputDebug:@"tap -> click"];
	g_tap_pending = NO;
	[self sendPrimaryClick];
}

- (void)sendPrimaryClick
{
	[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(YES)];
	[self sendMouseButtonEvent:GetLeftMouseButtonClickEvent(NO)];
}

- (void)handleWheel:(UIPanGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		g_uikit_scroll_while_locked = YES;
	if ([gesture state] != UIGestureRecognizerStateBegan &&
	    [gesture state] != UIGestureRecognizerStateChanged)
		return;

	CGPoint translation = [gesture translationInView:_session_view];
	[gesture setTranslation:CGPointZero inView:_session_view];
	[self showInputDebug:[NSString stringWithFormat:@"wheel (UIKit) x=%.1f y=%.1f", translation.x,
	                                                translation.y]];
	[self sendWheelNotchesX:(translation.x > 0) - (translation.x < 0)
	                      y:(translation.y > 0) - (translation.y < 0)];
}

// x / y: +1 / -1 per notch in view direction (down / right = towards the end)
- (void)sendWheelNotchesX:(int)x y:(int)y
{
	int direction = [[NSUserDefaults standardUserDefaults] boolForKey:@"ui.invert_wheel"] ? -1 : 1;
	int notch = RDPWheelNotch();
	CGPoint position = [self currentCursorViewPosition];
	if (y != 0)
		[_session sendInputEvent:[self eventDescriptorForMouseEvent:RDPWheelFlags(
		                                                                PTR_FLAGS_WHEEL,
		                                                                -y * direction * notch)
		                                                   position:position]];
	if (x != 0)
		[_session sendInputEvent:[self eventDescriptorForMouseEvent:RDPWheelFlags(
		                                                                PTR_FLAGS_HWHEEL,
		                                                                x * direction * notch)
		                                                   position:position]];
}

- (void)sendExtendedButton:(UINT16)button down:(BOOL)down
{
	CGPoint remote = [self remotePositionForSessionViewPosition:[self currentCursorViewPosition]];
	UINT16 flags = button | (down ? PTR_XFLAGS_DOWN : 0);
	[_session sendInputEvent:@{
		@"type" : @"xmouse",
		@"flags" : [NSNumber numberWithUnsignedShort:flags],
		@"coord_x" : [NSNumber numberWithUnsignedShort:(UINT16)lrintf(remote.x)],
		@"coord_y" : [NSNumber numberWithUnsignedShort:(UINT16)lrintf(remote.y)]
	}];
}

- (void)handleBackButton:(UITapGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		return;
	[self sendExtendedButton:PTR_XFLAGS_BUTTON1 down:YES];
	[self sendExtendedButton:PTR_XFLAGS_BUTTON1 down:NO];
}

- (void)handleForwardButton:(UITapGestureRecognizer *)gesture
{
	if (g_pointer_locked)
		return;
	[self sendExtendedButton:PTR_XFLAGS_BUTTON2 down:YES];
	[self sendExtendedButton:PTR_XFLAGS_BUTTON2 down:NO];
}

// Trackpad pinch: Ctrl + wheel on the remote side (zoom in browsers, Office, ...)
- (void)handleTrackpadPinch:(UIPinchGestureRecognizer *)gesture
{
	RDPKeyboard *keyboard = [RDPKeyboard getSharedRDPKeyboard];
	switch ([gesture state])
	{
		case UIGestureRecognizerStateBegan:
		{
			// keep the local viewport zoom out of it
			UIPinchGestureRecognizer *local = [_session_scrollview pinchGestureRecognizer];
			[local setEnabled:NO];
			[local setEnabled:YES];

			g_pinch_last_scale = 1.0f;
			g_pinch_remainder = 0.0f;
			[keyboard sendVirtualKey:VK_LCONTROL up:NO];
			g_pinch_ctrl_down = YES;
			break;
		}
		case UIGestureRecognizerStateChanged:
		{
			CGFloat scale = MAX(0.01f, [gesture scale]);
			g_pinch_remainder += logf(scale / g_pinch_last_scale) * 600.0f;
			g_pinch_last_scale = scale;

			int units = (int)MAX(-255.0f, MIN(255.0f, g_pinch_remainder));
			if (abs(units) >= 30)
			{
				[_session sendInputEvent:[self
				                             eventDescriptorForMouseEvent:RDPWheelFlags(
				                                                              PTR_FLAGS_WHEEL, units)
				                                                 position:[self
				                                                              currentCursorViewPosition]]];
				g_pinch_remainder -= units;
			}
			break;
		}
		default:
			if (g_pinch_ctrl_down)
				[keyboard sendVirtualKey:VK_LCONTROL up:YES];
			g_pinch_ctrl_down = NO;
			break;
	}
}

- (void)handleSingle3FingersTap:(UITapGestureRecognizer *)gesture
{
	// the session menu replaces the toolbar
	if (RDPMenuGestureEnabled())
		return;

	[_session setToolbarVisible:![_session toolbarVisible]];
	[self showSessionToolbar:[_session toolbarVisible]];
}

#pragma mark - Pointer lock (GameController mouse input)

- (void)setupPointerLock
{
	static BOOL registered = NO;
	NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
	[center removeObserver:self name:GCMouseDidConnectNotification object:nil];
	[center removeObserver:self name:GCMouseDidDisconnectNotification object:nil];
	[center removeObserver:self name:UIPointerLockStateDidChangeNotification object:nil];
	[center addObserver:self
	           selector:@selector(mouseAvailabilityChanged:)
	               name:GCMouseDidConnectNotification
	             object:nil];
	[center addObserver:self
	           selector:@selector(mouseAvailabilityChanged:)
	               name:GCMouseDidDisconnectNotification
	             object:nil];
	[center addObserver:self
	           selector:@selector(pointerLockStateChanged:)
	               name:UIPointerLockStateDidChangeNotification
	             object:nil];
	(void)registered;

	[self mouseAvailabilityChanged:nil];
}

- (void)mouseAvailabilityChanged:(NSNotification *)notification
{
	for (GCMouse *mouse in [GCMouse mice])
		[self attachMouse:mouse];

	[self setNeedsUpdateOfPrefersPointerLocked];
	[[self navigationController] setNeedsUpdateOfPrefersPointerLocked];
	[[self tabBarController] setNeedsUpdateOfPrefersPointerLocked];
	[self pointerLockStateChanged:nil];
}

- (void)pointerLockStateChanged:(NSNotification *)notification
{
	UIPointerLockState *state = [[[[self view] window] windowScene] pointerLockState];
	g_pointer_locked = state ? [state isLocked] : NO;
}

- (void)attachMouse:(GCMouse *)mouse
{
	GCMouseInput *input = [mouse mouseInput];
	if (!input)
		return;

	__block RDPSessionViewController *blockSelf = self; // MRC: do not retain

	[input setMouseMovedHandler:^(GCMouseInput *mouseInput, float deltaX, float deltaY) {
		if (!g_pointer_locked || ![blockSelf isViewLoaded])
			return;
		// GameController reports y upwards; apply the pointer speed / acceleration settings
		double speed = RDPDefaultDouble(@"ui.pointer_speed", 1.6);
		double gain = speed;
		if ([[NSUserDefaults standardUserDefaults] boolForKey:@"ui.pointer_acceleration"])
		{
			double magnitude = hypot(deltaX, deltaY);
			gain *= MAX(0.6, MIN(2.5, 0.6 + magnitude * 0.12));
		}
		[blockSelf moveCursorByViewportDelta:CGPointMake(deltaX * gain, -deltaY * gain)];
		[blockSelf primaryButtonMoved:hypot(deltaX * gain, deltaY * gain)];
	}];

	[[input leftButton] setPressedChangedHandler:^(GCControllerButtonInput *button, float value,
	                                               BOOL pressed) {
		if (!g_pointer_locked)
			return;
		if (pressed)
			[blockSelf primaryButtonDown];
		else
			[blockSelf primaryButtonUp];
	}];
	[[input rightButton] setPressedChangedHandler:^(GCControllerButtonInput *button, float value,
	                                                BOOL pressed) {
		if (g_pointer_locked)
			[blockSelf sendMouseButtonEvent:GetRightMouseButtonClickEvent(pressed)];
	}];
	[[input middleButton] setPressedChangedHandler:^(GCControllerButtonInput *button, float value,
	                                                 BOOL pressed) {
		if (g_pointer_locked)
			[blockSelf sendMouseButtonEvent:(PTR_FLAGS_BUTTON3 | (pressed ? PTR_FLAGS_DOWN : 0))];
	}];

	[[input scroll] setValueChangedHandler:^(GCControllerDirectionPad *dpad, float x, float y) {
		if (!g_pointer_locked)
			return;
		[blockSelf sendLockedScrollX:x y:y];
	}];

	NSArray<GCControllerButtonInput *> *aux = [input auxiliaryButtons];
	for (NSUInteger index = 0; index < [aux count] && index < 2; index++)
	{
		UINT16 xbutton = (index == 0) ? PTR_XFLAGS_BUTTON1 : PTR_XFLAGS_BUTTON2;
		[[aux objectAtIndex:index]
		    setPressedChangedHandler:^(GCControllerButtonInput *button, float value, BOOL pressed) {
			    if (g_pointer_locked)
				    [blockSelf sendExtendedButton:xbutton down:pressed];
		    }];
	}
}

- (void)detachMice
{
	for (GCMouse *mouse in [GCMouse mice])
	{
		GCMouseInput *input = [mouse mouseInput];
		[input setMouseMovedHandler:nil];
		[[input leftButton] setPressedChangedHandler:nil];
		[[input rightButton] setPressedChangedHandler:nil];
		[[input middleButton] setPressedChangedHandler:nil];
		[[input scroll] setValueChangedHandler:nil];
		for (GCControllerButtonInput *button in [input auxiliaryButtons])
			[button setPressedChangedHandler:nil];
	}
	g_pointer_locked = NO;
}

- (void)sendLockedScrollX:(float)x y:(float)y
{
	[self showInputDebug:[NSString stringWithFormat:@"scroll (GC%@) x=%.3f y=%.3f",
	                                                g_uikit_scroll_while_locked ? @", ignored" : @"",
	                                                x, y]];
	if (g_uikit_scroll_while_locked)
		return;

	// a notched wheel reports whole steps (1, 2, ...): one Windows notch each;
	// trackpads and free spinning / thumb wheels report fractions: smooth scrolling
	BOOL notchedY = fabsf(y) >= 1.0f && fabsf(y - roundf(y)) < 0.001f;
	BOOL notchedX = fabsf(x) >= 1.0f && fabsf(x - roundf(x)) < 0.001f;
	if (notchedY || notchedX)
	{
		// GameController: y up / x right are positive -> view direction
		int stepsY = notchedY ? -(int)roundf(y) : 0;
		int stepsX = notchedX ? (int)roundf(x) : 0;
		for (int i = 0; i < abs(stepsY); i++)
			[self sendWheelNotchesX:0 y:(stepsY > 0 ? 1 : -1)];
		for (int i = 0; i < abs(stepsX); i++)
			[self sendWheelNotchesX:(stepsX > 0 ? 1 : -1) y:0];
		if (notchedY)
			y = 0;
		if (notchedX)
			x = 0;
		if (x == 0 && y == 0)
			return;
	}

	CGFloat direction =
	    [[NSUserDefaults standardUserDefaults] boolForKey:@"ui.invert_trackpad"] ? 1.0f : -1.0f;
	g_locked_scroll_remainder.y += y * kWheelUnitsPerPoint * direction;
	g_locked_scroll_remainder.x += -x * kWheelUnitsPerPoint * direction;

	CGPoint position = [self currentCursorViewPosition];
	int vertical = (int)MAX(-255.0f, MIN(255.0f, g_locked_scroll_remainder.y));
	int horizontal = (int)MAX(-255.0f, MIN(255.0f, g_locked_scroll_remainder.x));
	if (vertical != 0)
	{
		[_session sendInputEvent:[self eventDescriptorForMouseEvent:RDPWheelFlags(PTR_FLAGS_WHEEL,
		                                                                          vertical)
		                                                   position:position]];
		g_locked_scroll_remainder.y -= vertical;
	}
	if (horizontal != 0)
	{
		[_session
		    sendInputEvent:[self eventDescriptorForMouseEvent:RDPWheelFlags(PTR_FLAGS_HWHEEL,
		                                                                    horizontal)
		                                             position:position]];
		g_locked_scroll_remainder.x -= horizontal;
	}
}

#pragma mark - Input debug overlay

- (void)showInputDebug:(NSString *)text
{
	if (![[NSUserDefaults standardUserDefaults] boolForKey:@"ui.input_debug"])
		return;

	static const NSInteger kDebugTag = 0x5244;
	UILabel *label = (UILabel *)[[self view] viewWithTag:kDebugTag];
	if (!label)
	{
		label = [[[UILabel alloc] init] autorelease];
		[label setTag:kDebugTag];
		[label setNumberOfLines:0];
		[label setFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium]];
		[label setTextColor:[UIColor whiteColor]];
		[label setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.6]];
		[label setUserInteractionEnabled:NO];
		[[self view] addSubview:label];
	}
	NSString *previous = [label text] ? [label text] : @"";
	NSArray *lines = [previous componentsSeparatedByString:@"\n"];
	if ([lines count] > 5)
		lines = [lines subarrayWithRange:NSMakeRange(0, 5)];
	[label setText:[NSString stringWithFormat:@"%@%@\n%@", g_pointer_locked ? @"[locked] " : @"",
	                                          text, [lines componentsJoinedByString:@"\n"]]];
	CGSize size = [label sizeThatFits:CGSizeMake(360, 200)];
	[label setFrame:CGRectMake(12, 40, size.width + 8, size.height)];
	[[self view] bringSubviewToFront:label];
}

#pragma mark - System shortcuts

// Cmd+Space (Win+Space, input method switch) is Spotlight on iPadOS; ask for priority
- (NSArray<UIKeyCommand *> *)keyCommands
{
	UIKeyCommand *winSpace = [UIKeyCommand keyCommandWithInput:@" "
	                                             modifierFlags:UIKeyModifierCommand
	                                                    action:@selector(sendWinSpace:)];
	[winSpace setWantsPriorityOverSystemBehavior:YES];
	return @[ winSpace ];
}

- (void)sendWinSpace:(id)sender
{
	RDPKeyboard *keyboard = [RDPKeyboard getSharedRDPKeyboard];
	// the Win key is already down (Cmd went through as Win); add the space bar
	[keyboard sendVirtualKey:(VK_LWIN | KBDEXT) up:NO];
	[keyboard sendVirtualKeyCode:VK_SPACE];
}

- (void)handleMenuLongPress:(UILongPressGestureRecognizer *)gesture
{
	if ([gesture state] != UIGestureRecognizerStateBegan || !RDPMenuGestureEnabled())
		return;
	if ([self presentedViewController])
		return;

	UIImpactFeedbackGenerator *haptic = [[[UIImpactFeedbackGenerator alloc]
	    initWithStyle:UIImpactFeedbackStyleMedium] autorelease];
	[haptic impactOccurred];

	__block RDPSessionViewController *blockSelf = self; // MRC: do not retain
	[RDPModernUI presentSessionMenuFrom:self
	    title:[_session sessionName]
	    scale:[self desktopScalePreference]
	    onAction:^(NSString *action) {
		    [blockSelf performSessionMenuAction:action];
	    }
	    onScale:^(NSInteger scale) {
		    [blockSelf applyDesktopScalePreference:scale];
	    }];
}

- (void)performSessionMenuAction:(NSString *)action
{
	RDPKeyboard *keyboard = [RDPKeyboard getSharedRDPKeyboard];
	if ([action isEqualToString:@"keyboard"])
		[self toggleKeyboard:nil];
	else if ([action isEqualToString:@"ctrlaltdel"])
	{
		[keyboard sendVirtualKey:VK_LCONTROL up:NO];
		[keyboard sendVirtualKey:VK_LMENU up:NO];
		[keyboard sendVirtualKey:(VK_DELETE | KBDEXT) up:NO];
		[keyboard sendVirtualKey:(VK_DELETE | KBDEXT) up:YES];
		[keyboard sendVirtualKey:VK_LMENU up:YES];
		[keyboard sendVirtualKey:VK_LCONTROL up:YES];
	}
	else if ([action isEqualToString:@"win"])
		[keyboard sendVirtualKeyCode:(VK_LWIN | KBDEXT)];
	else if ([action isEqualToString:@"taskview"])
	{
		[keyboard sendVirtualKey:(VK_LWIN | KBDEXT) up:NO];
		[keyboard sendVirtualKeyCode:VK_TAB];
		[keyboard sendVirtualKey:(VK_LWIN | KBDEXT) up:YES];
	}
	else if ([action isEqualToString:@"esc"])
		[keyboard sendEscapeKeyStroke];
	else if ([action isEqualToString:@"winspace"])
	{
		[keyboard sendVirtualKey:(VK_LWIN | KBDEXT) up:NO];
		[keyboard sendVirtualKeyCode:VK_SPACE];
		[keyboard sendVirtualKey:(VK_LWIN | KBDEXT) up:YES];
	}
	else if ([action isEqualToString:@"home"])
		[self switchSession:nil];
	else if ([action isEqualToString:@"disconnect"])
		[self disconnectSession:nil];
}

#pragma mark - Display scale

// 0 = automatic, otherwise the Windows scaling in percent
- (NSInteger)desktopScalePreference
{
	NSNumber *pref = objc_getAssociatedObject(self, &kDesktopScalePrefKey);
	if (pref)
		return [pref integerValue];
	return [[NSUserDefaults standardUserDefaults] integerForKey:@"ui.desktop_scale"];
}

- (UINT32)automaticDesktopScale
{
	TSXScreenOptions type = [[_session params] intForKey:@"screen_resolution_type"];
	if (!IsFitScreenOption(type))
		return 100;

	UIScreen *screen = [[[[self view] window] windowScene] screen];
	CGFloat scale = screen ? [screen nativeScale] : [[self traitCollection] displayScale];
	if (scale <= 0.0f)
		scale = 1.0f;
	scale *= FitScreenScale(type);

	// nearest 25%, like the Windows display settings
	long percent = lroundf(scale * 4.0f) * 25;
	return (UINT32)MAX(100, MIN(300, percent));
}

- (UINT32)desktopScaleFactorForSession:(RDPSession *)session
{
	NSInteger pref = [self desktopScalePreference];
	return pref >= 100 ? (UINT32)pref : [self automaticDesktopScale];
}

- (void)applyDesktopScalePreference:(NSInteger)pref
{
	objc_setAssociatedObject(self, &kDesktopScalePrefKey, [NSNumber numberWithInteger:pref],
	                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	[_session setDesktopScaleFactor:[self desktopScaleFactorForSession:_session]];

	// resend the current layout so the server picks up the new scale right away
	rdpSettings *settings = [_session getSessionParams];
	CGSize current = CGSizeMake(freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth),
	                            freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight));
	_requested_remote_size = current;
	[_session sendMonitorLayoutWithSize:current];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction
                        styleForRegion:(UIPointerRegion *)region
{
	return [UIPointerStyle hiddenPointerStyle];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch
{
	// the trackpad pinch only handles trackpad transform events, never touches
	if ([[gestureRecognizer name] isEqualToString:kTrackpadPinchName])
		return NO;

	// mouse / trackpad buttons go to the press recognizer; the touch tap and drag
	// recognizers are for the touch screen only
	BOOL indirect = ([touch type] == UITouchTypeIndirectPointer);
	if ([[gestureRecognizer name] isEqualToString:kPointerPressName])
	{
		_pointer_is_indirect = indirect;
		return indirect;
	}
	if (indirect && ([[gestureRecognizer name] isEqualToString:kTouchTapName] ||
	                 [[gestureRecognizer name] isEqualToString:kTouchPanName]))
		return NO;

	// the scroll recognizer only handles pointer scroll events, never touches
	if ([gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]] &&
	    [(UIPanGestureRecognizer *)gestureRecognizer allowedScrollTypesMask] != 0)
		return NO;

	_pointer_is_indirect = ([touch type] == UITouchTypeIndirectPointer);

	// the long press maps to a right-click / drag for touch input, which a connected
	// mouse handles through its own buttons instead
	if (_pointer_is_indirect &&
	    [gestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]])
		return NO;

	return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveEvent:(UIEvent *)event
{
	if ([[gestureRecognizer name] isEqualToString:kTrackpadPinchName])
		return [event type] == UIEventTypeTransform;
	return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer
{
	if ([[gestureRecognizer name] isEqualToString:kTrackpadPinchName] ||
	    [[otherGestureRecognizer name] isEqualToString:kTrackpadPinchName] ||
	    [[gestureRecognizer name] isEqualToString:kPointerPressName] ||
	    [[otherGestureRecognizer name] isEqualToString:kPointerPressName])
		return YES;

	BOOL panAndHold =
	    ([gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]] &&
	     [otherGestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) ||
	    ([gestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]] &&
	     [otherGestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]);
	return panAndHold;
}

@end

@implementation RDPSessionViewController (Private)

#pragma mark -
#pragma mark Helper functions

- (void)showConnectingViewWithText:(NSString *)text
{
	[self hideConnectingView];

	__block RDPSessionViewController *blockSelf = self; // MRC: do not retain
	UIViewController *host =
	    [RDPModernUI makeConnectingControllerWithTitle:text
	                                          subtitle:[_session sessionName]
	                                            cancel:^{
		                                            [blockSelf cancelButtonPressed:nil];
	                                            }];
	[self addChildViewController:host];
	[[host view] setFrame:[[self view] bounds]];
	[[host view]
	    setAutoresizingMask:UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight];
	[[self view] addSubview:[host view]];
	[host didMoveToParentViewController:self];
	objc_setAssociatedObject(self, &kConnectingHostKey, host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)hideConnectingView
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self
	                                         selector:@selector(hideConnectingView)
	                                           object:nil];
	UIViewController *host = objc_getAssociatedObject(self, &kConnectingHostKey);
	if (!host)
		return;

	[host willMoveToParentViewController:nil];
	UIView *hostView = [host view];
	[UIView animateWithDuration:0.25
	    animations:^{
		    [hostView setAlpha:0.0];
	    }
	    completion:^(BOOL finished) {
		    [hostView removeFromSuperview];
	    }];
	[host removeFromParentViewController];
	objc_setAssociatedObject(self, &kConnectingHostKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)endBackgroundTask
{
	if (_background_task == UIBackgroundTaskInvalid)
		return;

	[[UIApplication sharedApplication] endBackgroundTask:_background_task];
	_background_task = UIBackgroundTaskInvalid;
}

- (void)scheduleRemoteResize
{
	// a fixed resolution bookmark keeps its remote size
	if (!IsFitScreenOption([[_session params] intForKey:@"screen_resolution_type"]))
		return;

	// wait until the size settles, e.g. while a window is dragged or the device unfolds
	[self cancelRemoteResize];
	[self performSelector:@selector(sendRemoteResize) withObject:nil afterDelay:0.5];
}

- (void)cancelRemoteResize
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self
	                                         selector:@selector(sendRemoteResize)
	                                           object:nil];
}

- (void)sendRemoteResize
{
	UIWindowScene *scene = [[[self view] window] windowScene];
	if (!scene || [scene activationState] == UISceneActivationStateBackground)
		return;

	CGSize size = [self sizeForFitScreenForSession:_session];

	// check pending resize (server will resize soon)
	CGSize current = _requested_remote_size;
	if (CGSizeEqualToSize(current, CGSizeZero))
	{
		// no pending
		rdpSettings *settings = [_session getSessionParams];
		current = CGSizeMake(freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth),
		                     freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight));
	}

	// ignore same size
	if (CGSizeEqualToSize(size, current))
		return;

	_requested_remote_size = size;
	[_session sendMonitorLayoutWithSize:size];
}

- (CGRect)sessionViewportFrame
{
	// use full screen (ipad or 'Avoid Screen Edges' disabled)
	if (IsPad() || ![[NSUserDefaults standardUserDefaults] boolForKey:@"ui.avoid_screen_edges"])
		return [[self view] bounds];

	// if 'Avoid Screen Edges' enabled (only for iphone)
	UIEdgeInsets insets = [[self view] safeAreaInsets];
	CGRect bounds = [[self view] bounds];

	// landscape or iphone duo --> fill the home indicator area
	if ([self hasHinge] || bounds.size.width > bounds.size.height)
		insets.bottom = 0.0f;

	// opened iphone duo --> set gap at right side band
	if ([self isHingeOpen] && insets.right > insets.left)
		insets.left = insets.right;

	return UIEdgeInsetsInsetRect(bounds, insets);
}

- (void)installHingeInteraction
{
#if defined(__IPHONE_27_1) && (__IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_27_1)
	if (@available(iOS 27.1, *))
	{
		__block RDPSessionViewController *weakSelf = self;
		UIHingeInteraction *interaction = [[UIHingeInteraction alloc]
		    initWithUpdateHandler:^(UIHingeInteraction *hingeInteraction,
		                            UIHingeInteractionUpdate *update) {
			    (void)hingeInteraction;
			    UIHinge *hinge = [update hinge];

			    // this device is not iphone duo
			    if (!hinge)
				    return;

			    weakSelf->_has_hinge = YES;

			    UIHingeStatus hingeStatus = [hinge status];
			    BOOL open = (hingeStatus == UIHingeStatusPartiallyOpen ||
			                 hingeStatus == UIHingeStatusFullyOpen);
			    if (weakSelf->_hinge_open == open)
				    return;

			    weakSelf->_hinge_open = open;
			    [[weakSelf view] setNeedsLayout];
		    }];

		[[self view] addInteraction:interaction];
		[interaction release];
	}
#endif
}

// return YES (iphone duo)
// return NO (other devices)
- (BOOL)hasHinge
{
	return _has_hinge;
}

- (BOOL)isHingeOpen
{
	return _hinge_open;
}

- (void)fitSessionViewToViewport
{
	CGSize viewportSize = [_session_scrollview bounds].size;
	CGSize remoteSize = [_session_view bounds].size;
	if (viewportSize.width <= 0.0f || viewportSize.height <= 0.0f || remoteSize.width <= 0.0f ||
	    remoteSize.height <= 0.0f)
		return;

	CGFloat fitScale =
	    MIN(viewportSize.width / remoteSize.width, viewportSize.height / remoteSize.height);
	[_session_scrollview setMinimumZoomScale:fitScale];
	[_session_scrollview setMaximumZoomScale:MAX(2.0f, fitScale)];
	[_session_scrollview setZoomScale:fitScale animated:NO];
	[_session_scrollview setContentOffset:CGPointZero animated:NO];
	_last_session_viewport_size = viewportSize;
	[self centerSessionViewInViewport];
}

- (void)centerSessionViewInViewport
{
	CGSize viewportSize = [_session_scrollview bounds].size;
	CGRect sessionFrame = [_session_view frame];
	if (viewportSize.width <= 0.0f || viewportSize.height <= 0.0f ||
	    sessionFrame.size.width <= 0.0f || sessionFrame.size.height <= 0.0f)
		return;

	sessionFrame.origin.x = MAX((viewportSize.width - sessionFrame.size.width) * 0.5f, 0.0f);
	sessionFrame.origin.y = MAX((viewportSize.height - sessionFrame.size.height) * 0.5f, 0.0f);
	[_session_view setFrame:sessionFrame];

	[_session_scrollview
	    setContentSize:CGSizeMake(MAX(viewportSize.width, sessionFrame.size.width),
	                              MAX(viewportSize.height, sessionFrame.size.height))];
}

- (void)setKeyboardOverlap:(CGFloat)overlap
{
	// extend the scrollable area to push up using 2 finger
	UIEdgeInsets inset = [_session_scrollview contentInset];
	inset.bottom = overlap;
	[_session_scrollview setContentInset:inset];

	CGPoint offset = [_session_scrollview contentOffset];
	CGFloat viewportHeight = [_session_scrollview bounds].size.height;

	// cursor is usually located in typing area
	if (overlap > 0.0 && _has_cursor_view_position)
	{
		CGPoint cursor = [_session_scrollview convertPoint:_cursor_view_position
		                                          fromView:_session_view];
		CGFloat visibleBottom = offset.y + viewportHeight - overlap;
		CGFloat hiddenHeight = cursor.y + KEYBOARD_CURSOR_MARGIN - visibleBottom;
		if (hiddenHeight > 0.0)
			offset.y += hiddenHeight;
	}

	// stay within the scrollable range or scrolls back once the keyboard hides
	CGFloat maxOffsetY = [_session_scrollview contentSize].height + overlap - viewportHeight;
	offset.y = MAX(MIN(offset.y, maxOffsetY), 0.0);
	[_session_scrollview setContentOffset:offset animated:YES];
}

- (void)showSessionToolbar:(BOOL)show
{
	// already shown or hidden?
	if (_session_toolbar_visible == show)
		return;

	// Offset by the safe-area insets so the toolbar/buttons are not hidden behind
	// the status bar / notch / Dynamic Island on modern devices (and side notch
	// in landscape).
	UIEdgeInsets safe = [[self view] safeAreaInsets];
	// devices without a notch (e.g. iPad) have no top inset once the status bar is hidden,
	// so keep at least the system margin to the top edge
	safe.top = MAX(safe.top, [self systemMinimumLayoutMargins].leading);
	CGFloat toolbarWidth = [[self view] bounds].size.width - safe.left - safe.right;

	if (show)
	{
		[UIView animateWithDuration:0.4
		                      delay:0.0
		                    options:UIViewAnimationOptionCurveLinear
		                 animations:^{
			                 [_session_toolbar setFrame:CGRectMake(safe.left, safe.top,
			                                                       toolbarWidth, TOOLBAR_HEIGHT)];
		                 }
		                 completion:nil];
		_session_toolbar_visible = YES;
	}
	else
	{
		[UIView animateWithDuration:0.4
		                      delay:0.0
		                    options:UIViewAnimationOptionCurveLinear
		                 animations:^{
			                 [_session_toolbar setFrame:CGRectMake(safe.left, -TOOLBAR_HEIGHT,
			                                                       toolbarWidth, TOOLBAR_HEIGHT)];
		                 }
		                 completion:nil];
		_session_toolbar_visible = NO;
	}
}

- (void)initGestureRecognizers
{
	// single tap recognizer. A double-click is just two quick taps, which the server
	// coalesces on its own, so we avoid the latency of waiting for a double-tap to fail.
	UITapGestureRecognizer *singleTapRecognizer =
	    [[[UITapGestureRecognizer alloc] initWithTarget:self
	                                             action:@selector(handleSingleTap:)] autorelease];
	[singleTapRecognizer setNumberOfTouchesRequired:1];
	[singleTapRecognizer setNumberOfTapsRequired:1];
	[singleTapRecognizer setDelegate:self];
	[singleTapRecognizer setName:kTouchTapName];

	// long press gesture recognizer
	UILongPressGestureRecognizer *longPressRecognizer = [[[UILongPressGestureRecognizer alloc]
	    initWithTarget:self
	            action:@selector(handleLongPress:)] autorelease];
	[longPressRecognizer setMinimumPressDuration:0.3];
	[longPressRecognizer setAllowableMovement:12.0];
	[longPressRecognizer setDelegate:self];

	// One-finger movement behaves like a trackpad and moves the remote cursor relatively.
	UIPanGestureRecognizer *mousePanRecognizer =
	    [[[UIPanGestureRecognizer alloc] initWithTarget:self
	                                             action:@selector(handleMousePan:)] autorelease];
	[mousePanRecognizer setMinimumNumberOfTouches:1];
	[mousePanRecognizer setMaximumNumberOfTouches:1];
	[mousePanRecognizer setDelegate:self];
	[mousePanRecognizer setName:kTouchPanName];

	// Mouse / trackpad button: press and release go out immediately (double clicks, drags),
	// no tap recognition delay
	UILongPressGestureRecognizer *pointerPressRecognizer = [[[UILongPressGestureRecognizer alloc]
	    initWithTarget:self
	            action:@selector(handlePointerPress:)] autorelease];
	[pointerPressRecognizer setMinimumPressDuration:0.0];
	[pointerPressRecognizer setAllowableMovement:CGFLOAT_MAX];
	[pointerPressRecognizer setAllowedTouchTypes:@[ @(UITouchTypeIndirectPointer) ]];
	[pointerPressRecognizer setName:kPointerPressName];
	[pointerPressRecognizer setDelegate:self];

	// A connected mouse/trackpad moves the remote cursor absolutely while hovering.
	UIHoverGestureRecognizer *hoverRecognizer =
	    [[[UIHoverGestureRecognizer alloc] initWithTarget:self
	                                               action:@selector(handleHover:)] autorelease];
	[hoverRecognizer setDelegate:self];

	// Secondary mouse/trackpad button maps to a right-click. Standard tap recognizers
	// only track the primary button, so this needs its own recognizer.
	UITapGestureRecognizer *secondaryTapRecognizer = [[[UITapGestureRecognizer alloc]
	    initWithTarget:self
	            action:@selector(handleSecondaryTap:)] autorelease];
	[secondaryTapRecognizer setButtonMaskRequired:UIEventButtonMaskSecondary];
	[secondaryTapRecognizer setAllowedTouchTypes:@[@(UITouchTypeIndirectPointer)]];
	[secondaryTapRecognizer setDelegate:self];

	// Mouse wheel and trackpad scrolling are forwarded as remote wheel events. Setting a
	// scroll type mask lets this pan recognizer receive pointer scroll device events.
	UIPanGestureRecognizer *scrollRecognizer =
	    [[[UIPanGestureRecognizer alloc] initWithTarget:self
	                                             action:@selector(handleScroll:)] autorelease];
	[scrollRecognizer setAllowedScrollTypesMask:UIScrollTypeMaskContinuous];
	[scrollRecognizer setDelegate:self];

	// a notched mouse wheel: every step is one Windows wheel notch
	UIPanGestureRecognizer *wheelRecognizer =
	    [[[UIPanGestureRecognizer alloc] initWithTarget:self
	                                             action:@selector(handleWheel:)] autorelease];
	[wheelRecognizer setAllowedScrollTypesMask:UIScrollTypeMaskDiscrete];
	[wheelRecognizer setName:kWheelScrollName];
	[wheelRecognizer setDelegate:self];
	[_session_scrollview addGestureRecognizer:wheelRecognizer];

	// mouse back / forward buttons (when the pointer is not locked)
	for (NSInteger number = 4; number <= 5; number++)
	{
		UITapGestureRecognizer *sideButton = [[[UITapGestureRecognizer alloc]
		    initWithTarget:self
		            action:(number == 4 ? @selector(handleBackButton:)
		                                : @selector(handleForwardButton:))] autorelease];
		[sideButton setButtonMaskRequired:UIEventButtonMaskForButtonNumber(number)];
		[sideButton setAllowedTouchTypes:@[ @(UITouchTypeIndirectPointer) ]];
		[sideButton setDelegate:self];
		[_session_scrollview addGestureRecognizer:sideButton];
	}

	// double long press gesture recognizer
	UILongPressGestureRecognizer *doubleLongPressRecognizer = [[[UILongPressGestureRecognizer alloc]
	    initWithTarget:self
	            action:@selector(handleDoubleLongPress:)] autorelease];
	[doubleLongPressRecognizer setNumberOfTouchesRequired:2];
	[doubleLongPressRecognizer setMinimumPressDuration:0.3];

	// 3 finger, single tap gesture for showing/hiding the toolbar
	UITapGestureRecognizer *single3FingersTapRecognizer = [[[UITapGestureRecognizer alloc]
	    initWithTarget:self
	            action:@selector(handleSingle3FingersTap:)] autorelease];
	[single3FingersTapRecognizer setNumberOfTapsRequired:1];
	[single3FingersTapRecognizer setNumberOfTouchesRequired:3];
	[singleTapRecognizer requireGestureRecognizerToFail:longPressRecognizer];

	// Reserve one finger for the mouse; two fingers still pan/zoom the viewport.
	[[_session_scrollview panGestureRecognizer] setMinimumNumberOfTouches:2];
	// trackpad scrolling belongs to the remote session, not to the local viewport
	[[_session_scrollview panGestureRecognizer] setAllowedScrollTypesMask:0];

	// add gestures to scroll view
	[_session_scrollview addGestureRecognizer:singleTapRecognizer];
	[_session_scrollview addGestureRecognizer:longPressRecognizer];
	[_session_scrollview addGestureRecognizer:mousePanRecognizer];
	[_session_scrollview addGestureRecognizer:pointerPressRecognizer];
	[_session_scrollview addGestureRecognizer:hoverRecognizer];
	[_session_scrollview addGestureRecognizer:secondaryTapRecognizer];
	[_session_scrollview addGestureRecognizer:scrollRecognizer];
	[_session_scrollview addGestureRecognizer:doubleLongPressRecognizer];
	[_session_scrollview addGestureRecognizer:single3FingersTapRecognizer];

	// 3 finger long press: session menu (keyboard, disconnect, display scale, ...)
	UILongPressGestureRecognizer *menuRecognizer = [[[UILongPressGestureRecognizer alloc]
	    initWithTarget:self
	            action:@selector(handleMenuLongPress:)] autorelease];
	[menuRecognizer setNumberOfTouchesRequired:3];
	double menuDelay =
	    [[NSUserDefaults standardUserDefaults] doubleForKey:@"ui.menu_gesture_duration"];
	[menuRecognizer setMinimumPressDuration:(menuDelay > 0.2 ? menuDelay : 3.0)];
	[menuRecognizer setAllowableMovement:40.0];
	[_session_scrollview addGestureRecognizer:menuRecognizer];

	// trackpad pinch (transform events only, touch pinches still zoom the viewport)
	if ([[NSUserDefaults standardUserDefaults] integerForKey:@"ui.trackpad_pinch"] == 0)
	{
		UIPinchGestureRecognizer *trackpadPinch = [[[UIPinchGestureRecognizer alloc]
		    initWithTarget:self
		            action:@selector(handleTrackpadPinch:)] autorelease];
		[trackpadPinch setName:kTrackpadPinchName];
		[trackpadPinch setDelegate:self];
		[_session_scrollview addGestureRecognizer:trackpadPinch];
	}

	// Hide the system pointer over the session so only the remote cursor is visible.
	UIPointerInteraction *pointerInteraction =
	    [[[UIPointerInteraction alloc] initWithDelegate:self] autorelease];
	[_session_view addInteraction:pointerInteraction];
	UIPointerInteraction *rootPointerInteraction =
	    [[[UIPointerInteraction alloc] initWithDelegate:self] autorelease];
	[[self view] addInteraction:rootPointerInteraction];
}

- (void)suspendSession
{
	// suspend session and pop navigation controller
	[_session suspend];

	// pop current view controller
	[[self navigationController] popViewControllerAnimated:YES];
}

- (NSDictionary *)eventDescriptorForMouseEvent:(int)event position:(CGPoint)position
{
	CGPoint remote_position = [self remotePositionForSessionViewPosition:position];
	return [NSDictionary
	    dictionaryWithObjectsAndKeys:@"mouse", @"type", [NSNumber numberWithUnsignedShort:event],
	                                 @"flags",
	                                 [NSNumber numberWithUnsignedShort:lrintf(remote_position.x)],
	                                 @"coord_x",
	                                 [NSNumber numberWithUnsignedShort:lrintf(remote_position.y)],
	                                 @"coord_y", nil];
}

- (CGPoint)remotePositionForSessionViewPosition:(CGPoint)position
{
	rdpSettings *settings = [_session getSessionParams];
	CGSize viewSize = [_session_view bounds].size;
	CGFloat desktopWidth =
	    settings ? freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth) : 0;
	CGFloat desktopHeight =
	    settings ? freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight) : 0;

	if ((viewSize.width > 0.0f) && (desktopWidth > 0.0f))
		position.x = position.x * desktopWidth / viewSize.width;
	if ((viewSize.height > 0.0f) && (desktopHeight > 0.0f))
		position.y = position.y * desktopHeight / viewSize.height;

	if (desktopWidth > 0.0f)
		position.x = MIN(MAX(position.x, 0.0f), desktopWidth - 1.0f);
	if (desktopHeight > 0.0f)
		position.y = MIN(MAX(position.y, 0.0f), desktopHeight - 1.0f);

	return position;
}

- (CGPoint)sessionViewPositionForRemotePosition:(CGPoint)position
{
	rdpSettings *settings = [_session getSessionParams];
	CGSize viewSize = [_session_view bounds].size;
	CGFloat desktopWidth =
	    settings ? freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth) : 0;
	CGFloat desktopHeight =
	    settings ? freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight) : 0;

	if ((desktopWidth > 0.0f) && (viewSize.width > 0.0f))
		position.x = position.x * viewSize.width / desktopWidth;
	if ((desktopHeight > 0.0f) && (viewSize.height > 0.0f))
		position.y = position.y * viewSize.height / desktopHeight;

	return [self clampedSessionViewCursorPosition:position];
}

- (CGPoint)clampedSessionViewCursorPosition:(CGPoint)position
{
	CGSize viewSize = [_session_view bounds].size;
	if (viewSize.width > 0.0f)
		position.x = MIN(MAX(position.x, 0.0f), viewSize.width - 1.0f);
	if (viewSize.height > 0.0f)
		position.y = MIN(MAX(position.y, 0.0f), viewSize.height - 1.0f);
	return position;
}

- (CGPoint)currentCursorViewPosition
{
	if (!_has_cursor_view_position)
	{
		CGSize viewSize = [_session_view bounds].size;
		_cursor_view_position = CGPointMake(MAX(viewSize.width - 1.0, 0.0) * 0.5,
		                                    MAX(viewSize.height - 1.0, 0.0) * 0.5);
		_has_cursor_view_position = YES;
		[_session_view setRemoteCursorPosition:_cursor_view_position];
	}
	[_session_view showRemoteCursor];

	return _cursor_view_position;
}

- (void)moveCursorByViewportDelta:(CGPoint)delta
{
	CGPoint position = [self currentCursorViewPosition];
	CGFloat zoomScale = [_session_scrollview zoomScale];
	if (zoomScale <= 0.0)
		zoomScale = 1.0;

	position.x += delta.x / zoomScale;
	position.y += delta.y / zoomScale;
	position = [self clampedSessionViewCursorPosition:position];
	_cursor_view_position = position;
	_has_cursor_view_position = YES;
	_has_user_moved_cursor = YES;

	// Local prediction keeps the cursor responsive while the RDP event is in flight.
	[_session_view setRemoteCursorPosition:position];
	[self handleMouseMoveForPosition:position];
}

- (void)moveCursorToSessionViewPosition:(CGPoint)position
{
	position = [self clampedSessionViewCursorPosition:position];
	_cursor_view_position = position;
	_has_cursor_view_position = YES;
	_has_user_moved_cursor = YES;

	// Local prediction keeps the cursor responsive while the RDP event is in flight.
	[_session_view setRemoteCursorPosition:position];
	[_session_view showRemoteCursor];
	[self handleMouseMoveForPosition:position];
}

- (void)sendMouseButtonEvent:(int)event
{
	// typed text can not be changed anymore.
	[self commitTextInput];
	CGPoint position = [self currentCursorViewPosition];
	[_session sendInputEvent:[self eventDescriptorForMouseEvent:event position:position]];
}

- (void)handleMouseMoveForPosition:(CGPoint)position
{
	[_session sendInputEvent:[self eventDescriptorForMouseEvent:PTR_FLAGS_MOVE position:position]];
}

- (BOOL)isKeyboardActive
{
	return [_dummy_textfield isFirstResponder];
}

- (void)resetTextInput
{
	[_dummy_textfield setText:@""];
	[_sent_text release];
	_sent_text = [@"" retain];
}

- (void)commitTextInput
{
	if ([[_dummy_textfield text] length] == 0)
		return;

	// send the text being composed as it is
	[_dummy_textfield unmarkText];
	[self textInputChanged:_dummy_textfield];
	[self resetTextInput];
}

- (BOOL)isLandscape
{
	CGSize size = [[self view] bounds].size;
	return size.width > size.height;
}

- (CGFloat)advancedKeyboardHeight
{
	// before the system keyboard was shown in this orientation, use a typical height
	if ([self isLandscape])
		return (_keyboard_height_landscape > 0.0) ? _keyboard_height_landscape
		                                          : (IsPad() ? 400.0 : 200.0);
	return (_keyboard_height_portrait > 0.0) ? _keyboard_height_portrait
	                                         : (IsPad() ? 320.0 : 290.0);
}

@end
