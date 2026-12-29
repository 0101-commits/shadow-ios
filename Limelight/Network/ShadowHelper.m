//
//  ShadowHelper.m
//  Shadow
//
//  Talks to the "Shadow Host" helper that runs next to Apollo on the
//  host PC (HTTP on port 47880, reached over Tailscale at the same
//  address the user entered for the host).
//
//  The PIN and the host address are never logged here.
//  The PIN only goes to a PC that is reached over Tailscale (ShadowTailnet.h).
//

#import "ShadowHelper.h"
#import "ShadowTailnet.h"
#import "Utils.h"

static const int kShadowHelperPort = 47880;

// How long to keep offering the PIN while the host has no pending pairing request yet
// (the text of the pairing dialog names this time)
static const NSTimeInterval kPairRetryWindow = 15;

// The helper waits up to ~20 s for Apollo to start before it answers
static const NSTimeInterval kPrepareTimeout = 35;

static NSInteger pairGeneration;

@implementation ShadowHelper

+ (NSURLSession*) session {
    static NSURLSession* session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.HTTPCookieStorage = nil;
        config.URLCache = nil;
        config.connectionProxyDictionary = @{}; // straight to the PC, not through a proxy set for the Wi-Fi
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

+ (NSString*) hostNameOf:(TemporaryHost*)host {
    NSString* addressPort = host.address != nil ? host.address : host.activeAddress;
    if (addressPort.length == 0) {
        return nil;
    }
    NSString* address = [Utils addressPortStringToAddress:addressPort];
    if (address.length == 0) {
        return nil;
    }
    return [address lowercaseString];
}

// The helper only accepts its own Tailscale name, MagicDNS name or Tailscale IP
// in the Host header, so use the address the user typed for this host first.
+ (NSURL*) urlForName:(NSString*)address path:(NSString*)path {
    if (address.length == 0) {
        return nil;
    }
    if ([address containsString:@":"]) {
        // IPv6 literal
        address = [NSString stringWithFormat:@"[%@]", address];
    }
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:%d%@", address, kShadowHelperPort, path]];
}

+ (NSURL*) urlForHost:(TemporaryHost*)host path:(NSString*)path {
    return [self urlForName:[self hostNameOf:host] path:path];
}

// Blocking. Returns the HTTP status code, or 0 when the helper could not be reached.
+ (NSInteger) send:(NSString*)method to:(NSURL*)url body:(NSDictionary*)body timeout:(NSTimeInterval)timeout json:(NSDictionary**)json {
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:timeout];
    request.HTTPMethod = method;
    if (body != nil) {
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }

    __block NSInteger status = 0;
    __block NSDictionary* parsed = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[[self session] dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
        if (error == nil && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            status = ((NSHTTPURLResponse*)response).statusCode;
            if (data != nil) {
                id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([obj isKindOfClass:[NSDictionary class]]) {
                    parsed = obj;
                }
            }
        }
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);

    if (json != NULL) {
        *json = parsed;
    }
    return status;
}

+ (NSInteger) nextPairGeneration {
    @synchronized (self) {
        return ++pairGeneration;
    }
}

+ (BOOL) isCurrentPairGeneration:(NSInteger)generation {
    @synchronized (self) {
        return generation == pairGeneration;
    }
}

+ (void) sendPairingPin:(NSString*)pin forHost:(TemporaryHost*)host pairingAddress:(NSString*)pairingAddress {
    NSInteger generation = [self nextPairGeneration];
    NSString* name = [self hostNameOf:host];
    if (name.length == 0 || pin.length == 0) {
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:kPairRetryWindow];

        // Moonlight's pairing request only reaches the host a moment after the PIN
        // is shown, and Apollo takes the PIN only while that request is waiting.
        // Until then the helper answers 409, so keep trying for a while.
        while ([self isCurrentPairGeneration:generation]) {
            // Checked before every try, and the request goes to the checked address so that
            // a second name lookup cannot lead somewhere else.
            char address[NI_MAXHOST];
            if (!ShadowPairingTarget(name.UTF8String, pairingAddress.UTF8String, address, sizeof(address))) {
                if ([deadline timeIntervalSinceNow] > 0) {
                    // The lookup itself may just have switched Tailscale on (VPN On Demand)
                    sleep(1);
                    continue;
                }
                Log(LOG_W, @"Shadow: host is not reached through Tailscale, PIN not sent");
                return;
            }
            NSInteger status = [self send:@"POST" to:[self urlForName:@(address) path:@"/api/pair"] body:@{@"pin": pin} timeout:5 json:nil];
            if (status == 200) {
                Log(LOG_I, @"Shadow: helper entered the pairing PIN");
                return;
            }
            if ((status != 409 && status != 502) || [deadline timeIntervalSinceNow] <= 0) {
                Log(LOG_W, @"Shadow: helper did not enter the pairing PIN (HTTP %ld)", (long)status);
                return;
            }
            sleep(1);
        }
    });
}

+ (BOOL) prepareHost:(TemporaryHost*)host {
    NSURL* pingUrl = [self urlForHost:host path:@"/api/ping"];
    NSURL* prepareUrl = [self urlForHost:host path:@"/api/prepare"];
    if (pingUrl == nil || prepareUrl == nil) {
        return NO;
    }

    // Short check first so hosts without the helper fall back quickly
    NSDictionary* ping = nil;
    if ([self send:@"GET" to:pingUrl body:nil timeout:2 json:&ping] != 200 ||
        ![ping[@"shadow"] isEqual:@"host"]) {
        Log(LOG_I, @"Shadow: no helper answered");
        return NO;
    }

    NSDictionary* result = nil;
    NSInteger status = [self send:@"POST" to:prepareUrl body:@{@"launch": @NO} timeout:kPrepareTimeout json:&result];
    Log(LOG_I, @"Shadow: prepare returned HTTP %ld", (long)status);
    return status == 200 && [result[@"ok"] isEqual:@YES];
}

+ (void) prepareHostInBackground:(TemporaryHost*)host {
    NSURL* url = [self urlForHost:host path:@"/api/prepare"];
    if (url == nil) {
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [self send:@"POST" to:url body:@{@"launch": @NO} timeout:kPrepareTimeout json:nil];
    });
}

@end
