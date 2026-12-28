//
//  ShadowHelper.h
//  Shadow
//
//  Talks to the "Shadow Host" helper that runs next to Apollo on the
//  host PC (HTTP on port 47880, reached over Tailscale at the same
//  address the user entered for the host).
//

#import "TemporaryHost.h"

@interface ShadowHelper : NSObject

// Sends the pairing PIN to the helper on a background queue so the user
// does not have to type it. Retries for ~15 s while the host has no pending
// pairing request yet. A newer call cancels an older one. Never blocks.
// The PIN only goes to a PC that is reached over Tailscale; for any other the user
// types it. pairingAddress is the address the pairing request itself goes to
// (host.activeAddress can change while pairing runs).
+ (void) sendPairingPin:(NSString*)pin forHost:(TemporaryHost*)host pairingAddress:(NSString*)pairingAddress;

// Asks the helper to start Apollo if it is stopped and waits for the
// answer (up to ~35 s). Returns YES when the helper reports Apollo is
// running. Returns NO quickly (~2 s) when no helper answers.
// Blocking: never call on the main thread.
+ (BOOL) prepareHost:(TemporaryHost*)host;

// Same request as prepareHost:, fire-and-forget.
+ (void) prepareHostInBackground:(TemporaryHost*)host;

@end
