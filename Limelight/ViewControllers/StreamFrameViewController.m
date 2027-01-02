//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "ShadowHelper.h"
#import "ShadowKeyBar.h"

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    UILabel *_qualityPill;
    NSTimer *_qualityTimer;
    NSInteger _qualityTicks;
    BOOL _pathRefreshing;
    BOOL _leaving;
    ShadowKeyBar *_keyBar;
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"%@ 화면 여는 중", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhite];
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped:)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"왼쪽 끝에서 밀면 메뉴(잠깐 나가기, 끝내기, 키 보내기)"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        _leaving = YES;
        [_qualityTimer invalidate];
        _qualityTimer = nil;
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];

    _leaving = YES;
    [_qualityTimer invalidate];
    _qualityTimer = nil;
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    // Shadow: an open menu or question belongs to this screen and goes with it
    [self shadowDismissOpenDialog];
    [self.navigationController popToRootViewControllerAnimated:YES];
}

- (void) shadowDismissOpenDialog {
    if (self.presentedViewController != nil) {
        [self dismissViewControllerAnimated:NO completion:nil];
    }
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [ShadowHelper takeReconnectRequest];
    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [ShadowHelper takeReconnectRequest];
    [self returnToMainFrame];
}

#if !TARGET_OS_TV
// Shadow: a deliberate swipe from the left edge opens a menu instead of ending the stream
- (void)edgeSwiped:(UIScreenEdgePanGestureRecognizer*)recognizer {
    if (recognizer.state != UIGestureRecognizerStateEnded) {
        return;
    }
    if (self.presentedViewController != nil) {
        return;
    }
    // Shadow: a short brush on the edge is not a swipe
    if ([recognizer translationInView:self.view].x < 40) {
        return;
    }
    Log(LOG_I, @"User swiped from the left edge");
    [self shadowShowStreamMenu];
}
#endif

- (void) shadowPresentSheet:(UIAlertController*)sheet {
    // iPad shows action sheets as popovers
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(24, self.view.bounds.size.height / 2, 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void) shadowShowStreamMenu {
    UIAlertController* menu = [UIAlertController alertControllerWithTitle:nil
                                                                  message:@"잠깐 나가기는 집 PC에서 실행 중인 앱을 그대로 두고, 끝내기는 닫습니다"
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:@"끝내기" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        UIAlertController* confirm = [Utils confirmEndOfApp:self.streamConfig.appName action:@"끝내기" cancel:@"계속 보기" handler:^{
            [self shadowEndStream];
        }];
        [self presentViewController:confirm animated:YES completion:nil];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"키 보내기" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self shadowShowKeyBar];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"잠깐 나가기" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        Log(LOG_I, @"Shadow: short exit, the app keeps running on the host");
        [ShadowHelper takeReconnectRequest];
        [self returnToMainFrame];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"계속 보기" style:UIAlertActionStyleCancel handler:nil]];
    [self shadowPresentSheet:menu];
}

- (void) shadowEndStream {
    Log(LOG_I, @"Shadow: end, closing the app on the host");
    NSString* name = [ShadowHelper streamHostName];
    [ShadowHelper takeReconnectRequest];
    [self returnToMainFrame];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Give the stream a moment to stop before the app closes
        sleep(1);
        NSInteger status = [ShadowHelper quitAppForName:name];
        if (status != 200) {
            Log(LOG_W, @"Shadow: helper did not close the app (HTTP %ld)", (long)status);
        }
    });
}

- (void) shadowSendKeys:(NSArray<NSNumber*>*)keys {
    // The key bar stays open, so two quick taps must not mix their key presses
    static dispatch_queue_t keyQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keyQueue = dispatch_queue_create("com.shadow.keys", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    dispatch_async(keyQueue, ^{
        char modifiers = 0;
        for (NSNumber* key in keys) {
            short vk = key.shortValue;
            if (vk == SHADOW_VK_SHIFT) modifiers |= MODIFIER_SHIFT;
            else if (vk == SHADOW_VK_CONTROL) modifiers |= MODIFIER_CTRL;
            else if (vk == SHADOW_VK_MENU) modifiers |= MODIFIER_ALT;
            else if (vk == SHADOW_VK_LWIN) modifiers |= MODIFIER_META;
            LiSendKeyboardEvent(0x8000 | vk, KEY_ACTION_DOWN, modifiers);
            usleep(30 * 1000);
        }
        usleep(50 * 1000);
        for (NSNumber* key in [keys reverseObjectEnumerator]) {
            short vk = key.shortValue;
            LiSendKeyboardEvent(0x8000 | vk, KEY_ACTION_UP, modifiers);
            if (vk == SHADOW_VK_SHIFT) modifiers &= ~MODIFIER_SHIFT;
            else if (vk == SHADOW_VK_CONTROL) modifiers &= ~MODIFIER_CTRL;
            else if (vk == SHADOW_VK_MENU) modifiers &= ~MODIFIER_ALT;
            else if (vk == SHADOW_VK_LWIN) modifiers &= ~MODIFIER_META;
            usleep(30 * 1000);
        }
    });
}

- (void) shadowShowKeyBar {
    if (_keyBar.superview != nil) {
        [self.view bringSubviewToFront:_keyBar];
        return;
    }
    __weak StreamFrameViewController* weakSelf = self;
    _keyBar = [[ShadowKeyBar alloc] initWithSendKeys:^(NSArray<NSNumber*>* keys) {
        [weakSelf shadowSendKeys:keys];
    }];
    [_keyBar showInView:self.view];
}

// Quality pill: the route Tailscale took and the round trip time, not frames per second
- (void) shadowStartQualityPill {
    if (_qualityPill == nil) {
        _qualityPill = [[UILabel alloc] init];
        _qualityPill.font = [UIFont boldSystemFontOfSize:11];
        _qualityPill.textColor = [UIColor whiteColor];
        _qualityPill.textAlignment = NSTextAlignmentCenter;
        _qualityPill.layer.cornerRadius = 9;
        _qualityPill.layer.masksToBounds = YES;
        _qualityPill.alpha = 0.85;
        _qualityPill.userInteractionEnabled = NO;
        [self.view addSubview:_qualityPill];
    }
    [_qualityTimer invalidate];
    _qualityTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(shadowUpdateQualityPill) userInfo:nil repeats:YES];
    [self shadowUpdateQualityPill];
}

- (void) shadowUpdateQualityPill {
    // Shadow: ask the helper for the route every 10 s (relay can turn direct mid-stream)
    if (++_qualityTicks % 5 == 0 && !_pathRefreshing) {
        _pathRefreshing = YES;
        NSString* name = [ShadowHelper streamHostName];
        __weak StreamFrameViewController* weakSelf = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            [ShadowHelper refreshPathForName:name timeout:3];
            dispatch_async(dispatch_get_main_queue(), ^{
                StreamFrameViewController* strongSelf = weakSelf;
                if (strongSelf != nil) {
                    strongSelf->_pathRefreshing = NO;
                }
            });
        });
    }
    uint32_t rtt = 0, variance = 0;
    BOOL haveRtt = LiGetEstimatedRttInfo(&rtt, &variance);
    BOOL relay = [ShadowHelper lastPathIsRelay];
    NSString* route = relay ? @"중계" : ([ShadowHelper lastPath].length > 0 ? @"직접" : @"연결");
    NSString* text = haveRtt ? [NSString stringWithFormat:@"%@ %ums", route, rtt] : route;
    BOOL good = !relay && (!haveRtt || rtt < 80);
    _qualityPill.text = text;
    _qualityPill.backgroundColor = good ? [UIColor colorWithRed:0.15 green:0.55 blue:0.3 alpha:1] : [UIColor colorWithRed:0.85 green:0.45 blue:0.1 alpha:1];
    [_qualityPill sizeToFit];
    CGSize size = CGSizeMake(_qualityPill.bounds.size.width + 16, 18);
    UIEdgeInsets safe = self.view.safeAreaInsets;
    _qualityPill.frame = CGRectMake(self.view.bounds.size.width - safe.right - size.width - 8, safe.top + 6, size.width, size.height);
    [self.view bringSubviewToFront:_qualityPill];
}

// After a dropped connection, connect again (up to 2 times within a minute) instead of an error box
static int shadowReconnectCount;
static CFAbsoluteTime shadowLastReconnect;

- (BOOL) shadowTryReconnect {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - shadowLastReconnect > 60) {
        shadowReconnectCount = 0;
    }
    if (shadowReconnectCount >= 2) {
        return NO;
    }
    shadowReconnectCount++;
    shadowLastReconnect = now;
    [self shadowDismissOpenDialog];
    Log(LOG_I, @"Shadow: connection dropped, reconnecting (%d/2)", shadowReconnectCount);

    _stageLabel.hidden = NO;
    [_stageLabel setText:[NSString stringWithFormat:@"연결이 끊겨 다시 연결하는 중 (%d/2)", shadowReconnectCount]];
    [_stageLabel sizeToFit];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    [self.view bringSubviewToFront:_stageLabel];

    [ShadowHelper requestReconnect];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // The user may have left in the meantime; that exit already cleared the request
        if (self->_leaving) {
            return;
        }
        [self returnToMainFrame];
    });
    return YES;
}


- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_leaving) {
            return;
        }
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];

        [self shadowStartQualityPill];
        
        if (self->_settings.statsOverlay) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        // Shadow: the user may have left while the port test was running; a late
        // reconnect request would open the stream again after that exit
        if (self->_leaving) {
            return;
        }
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"연결하지 못함";
            message = @"지금 네트워크가 화면 전송을 막고 있습니다.\n할 일: 다른 네트워크에서 다시 시도";
        }
        else {
            if (errorCode != ML_ERROR_GRACEFUL_TERMINATION && [self shadowTryReconnect]) {
                return;
            }
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"연결하지 못함";
                    message = @"집 PC에서 화면이 오지 않았습니다.\n할 일: 집 PC의 방화벽 설정을 보고 다시 시도";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\n방화벽에서 열어야 할 포트:\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"연결하지 못함";
                    message = @"네트워크가 느려 화면을 받지 못했습니다.\n할 일: 설정에서 비트레이트를 낮추거나 더 빠른 네트워크에서 다시 시도";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"연결하지 못함";
                    message = @"집 PC가 화면을 보내다 멈췄습니다.\n할 일: 집 PC에서 보호된 영상(OTT)을 닫고 다시 시도. 계속되면 집 PC를 다시 켜기";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"연결하지 못함";
                    message = @"집 PC가 화면을 만들지 못했습니다.\n할 일: 설정에서 HDR을 끄거나 해상도를 바꿔 다시 시도";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"연결이 끊김";
                    message = [NSString stringWithFormat: @"집 PC와 연결이 끊겼습니다(오류 %@).\n할 일: 첫 화면에서 다시 연결", errorString];
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self shadowDismissOpenDialog];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        // Shadow: the stage names are English terms for developers and stay in the log
        [self->_stageLabel setText:[NSString stringWithFormat:@"%@ 화면 여는 중", self.streamConfig.appName]];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"화면을 여는 도중에 멈췄습니다(%s, 오류 %d).\n할 일: 집 PC에서 Apollo가 켜져 있는지 보고 다시 시도", stageName, errorCode];
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\n방화벽에서 열어야 할 포트:\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\n지금 네트워크가 화면 전송을 막고 있습니다. 다른 네트워크에서 다시 시도하세요."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"연결하지 못함"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self shadowDismissOpenDialog];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"연결하지 못함"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self shadowDismissOpenDialog];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"집 PC와 연결이 느림\n설정에서 비트레이트 낮추기"];
                }
                else {
                    [self updateOverlayText:@"집 PC와 연결이 불안정함"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [ShadowHelper takeReconnectRequest];
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

@end
