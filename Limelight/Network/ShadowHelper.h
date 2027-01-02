//
//  ShadowHelper.h
//  Shadow
//
//  Talks to the "Shadow Host" helper that runs next to Apollo on the
//  host PC (HTTP on port 47880, reached over Tailscale at the same
//  address the user entered for the host), and draws the connect panel
//  that shows the automatic connection steps.
//

#import <UIKit/UIKit.h>
#import "TemporaryHost.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^ShadowPinResult)(BOOL entered, NSString* _Nullable message);

@interface ShadowHelper : NSObject

// Sends the pairing PIN to the helper on a background queue so the user
// does not have to type it. Retries for ~15 s while the host has no pending
// pairing request yet. A newer call cancels an older one. Never blocks.
// The PIN only goes to a PC that is reached over Tailscale; for any other the
// completion says so and the user types it. pairingAddress is the address the pairing
// request itself goes to (host.activeAddress can change while pairing runs).
// The completion runs on the main queue with the helper's reason on failure.
+ (void) sendPairingPin:(NSString*)pin forHost:(TemporaryHost*)host pairingAddress:(nullable NSString*)pairingAddress completion:(nullable ShadowPinResult)completion;
+ (void) cancelPairing;

// YES when a tunnel interface holds a Tailscale (100.64.0.0/10) address.
+ (BOOL) isTailnetUp;

// Looks the name up once so iOS VPN On Demand can switch Tailscale on. Blocking, short.
+ (void) touchName:(NSString*)name;

// The host part of the address the user entered (no port).
+ (nullable NSString*) hostNameOf:(TemporaryHost*)host;
+ (BOOL) isIPAddress:(NSString*)name;

// Blocking calls. Never on the main thread. They return the HTTP status, or 0 when
// the helper could not be reached, and the parsed JSON body when there is one.
+ (NSInteger) pingHost:(TemporaryHost*)host timeout:(NSTimeInterval)timeout;
+ (NSInteger) statusForHost:(TemporaryHost*)host json:(NSDictionary* _Nullable * _Nullable)json;
+ (NSInteger) prepareHost:(TemporaryHost*)host json:(NSDictionary* _Nullable * _Nullable)json;
+ (NSInteger) quitAppOnHost:(TemporaryHost*)host;
+ (NSInteger) quitAppForName:(nullable NSString*)name;

// Turns a short Tailscale name into the full MagicDNS name the helper reports
// (VPN On Demand only reacts to full names). Returns the input when it can't.
+ (NSString*) fullNameForTypedAddress:(NSString*)typed;
// YES when dns is the full MagicDNS name (*.ts.net) of the PC with this short name.
+ (BOOL) isFullName:(nullable NSString*)dns ofName:(nullable NSString*)name;

// "error" and "action" from a helper reply, as one Korean line for the screen.
+ (NSString*) messageFromJson:(nullable NSDictionary*)json fallback:(NSString*)fallback;

// What the last connect learned about the route ("direct", "derp", "local", ...)
+ (void) setLastPath:(nullable NSString*)path;
+ (nullable NSString*) lastPath;
+ (BOOL) lastPathIsRelay;
// Ask the helper for the route again (Tailscale often starts on a relay and
// switches to a direct path a few seconds later). Keeps the last value when
// the helper does not answer. Blocks: call it off the main thread.
+ (void) refreshPathForName:(nullable NSString*)name timeout:(NSTimeInterval)timeout;

// Helper name of the host being streamed (set when a stream is prepared).
// The stream address can be the LAN address, which the helper does not accept.
+ (void) setStreamHostName:(nullable NSString*)name;
+ (nullable NSString*) streamHostName;

// Work or game mode (stored in user defaults).
+ (BOOL) gameMode;
+ (void) setGameMode:(BOOL)on;

// Ask the main screen to connect again after the stream dropped.
+ (void) requestReconnect;
+ (BOOL) takeReconnectRequest;

@end

typedef NS_ENUM(NSInteger, ShadowStepState) {
    ShadowStepWaiting,
    ShadowStepRunning,
    ShadowStepDone,
    ShadowStepBlocked,
};

// The six automatic steps (network, host check, host ready, pairing, app, screen)
// and, when one is stuck, the reason and one thing to do.
@interface ShadowConnectView : UIView

- (instancetype) initWithHostName:(NSString*)name;
- (void) setStep:(NSInteger)index state:(ShadowStepState)state detail:(nullable NSString*)detail;
- (void) showMessage:(nullable NSString*)message;
- (void) showBlocked:(NSString*)message actionTitle:(nullable NSString*)title action:(nullable void (^)(void))action;
- (void) presentInWindow;
- (void) dismiss;

@property (nonatomic, copy, nullable) void (^onCancel)(void);

@end

NS_ASSUME_NONNULL_END
