//
//  ShadowHelper.m
//  Shadow
//
//  Talks to the "Shadow Host" helper that runs next to Apollo on the
//  host PC (HTTP on port 47880, reached over Tailscale at the same
//  address the user entered for the host), and draws the connect panel.
//
//  The PIN and the host address are never logged here.
//  The PIN only goes to an address inside the user's own Tailscale network.
//

#import "ShadowHelper.h"
#import "ShadowTailnet.h"
#import "Utils.h"

#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <arpa/inet.h>

static const int kShadowHelperPort = 47880;

// How long to keep offering the PIN while the host has no pending pairing request yet
static const NSTimeInterval kPairRetryWindow = 15;

// The helper waits up to ~20 s for Apollo to start before it answers
static const NSTimeInterval kPrepareTimeout = 35;

static NSInteger pairGeneration;
static NSString* lastPath;
static NSString* streamHostName;
static BOOL reconnectRequested;

static NSString* const kGameModeKey = @"ShadowGameMode";

// Name of the interfaces iOS gives to VPN apps
static const char* const kTunnelPrefix = "utun";

@implementation ShadowHelper

+ (NSURLSession*) session {
    static NSURLSession* session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.HTTPCookieStorage = nil;
        config.URLCache = nil;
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

+ (BOOL) isIPAddress:(NSString*)name {
    struct in_addr v4;
    struct in6_addr v6;
    return inet_pton(AF_INET, name.UTF8String, &v4) == 1 || inet_pton(AF_INET6, name.UTF8String, &v6) == 1;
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
    if (url == nil) {
        return 0;
    }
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

+ (NSString*) messageFromJson:(NSDictionary*)json fallback:(NSString*)fallback {
    NSString* error = [json[@"error"] isKindOfClass:[NSString class]] ? json[@"error"] : nil;
    NSString* action = [json[@"action"] isKindOfClass:[NSString class]] ? json[@"action"] : nil;
    if (error.length == 0) {
        return fallback;
    }
    if (action.length == 0) {
        return error;
    }
    return [NSString stringWithFormat:@"%@\n할 일: %@", error, action];
}

#pragma mark - Pairing

// The numeric Tailscale address of the PC, or nil when the name does not lead into
// the user's own Tailscale network right now. Blocking (name lookup).
+ (NSString*) tailnetAddressOf:(NSString*)name {
    char address[NI_MAXHOST];
    if (name.length == 0 || !ShadowTailnetAddressOfName(name.UTF8String, kTunnelPrefix, address, sizeof(address))) {
        return nil;
    }
    return [NSString stringWithUTF8String:address];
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

+ (void) cancelPairing {
    [self nextPairGeneration];
}

+ (void) sendPairingPin:(NSString*)pin forHost:(TemporaryHost*)host {
    [self sendPairingPin:pin forHost:host completion:nil];
}

+ (void) sendPairingPin:(NSString*)pin forHost:(TemporaryHost*)host completion:(ShadowPinResult)completion {
    NSInteger generation = [self nextPairGeneration];
    NSString* name = [self hostNameOf:host];
    NSString* active = host.activeAddress.length > 0 ? [Utils addressPortStringToAddress:host.activeAddress] : nil;
    void (^finish)(BOOL, NSString*) = ^(BOOL entered, NSString* message) {
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([self isCurrentPairGeneration:generation]) {
                    completion(entered, message);
                }
            });
        }
    };
    if (name.length == 0 || pin.length == 0) {
        finish(NO, @"집 PC 주소가 없음");
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:kPairRetryWindow];

        // Moonlight's pairing request only reaches the host a moment after the PIN
        // is shown, and Apollo takes the PIN only while that request is waiting.
        // Until then the helper answers 409, so keep trying for a while.
        while ([self isCurrentPairGeneration:generation]) {
            // The PIN proves which PC is the right one, so it never leaves the user's own
            // Tailscale network. Checked before every try, and the request goes to the
            // checked address so that a second name lookup cannot lead somewhere else.
            // Moonlight pairs with the active address, so that has to be the same PC.
            BOOL tailnetUp = [self isTailnetUp];
            NSString* address = [self tailnetAddressOf:name];
            if (address == nil || ![address isEqualToString:[self tailnetAddressOf:active]]) {
                if (!tailnetUp && [deadline timeIntervalSinceNow] > 0) {
                    // The lookup itself may just have switched Tailscale on (VPN On Demand)
                    sleep(1);
                    continue;
                }
                Log(LOG_W, @"Shadow: host is not reached through Tailscale, PIN not sent");
                finish(NO, @"Tailscale로 연결된 PC가 아니어서 PIN을 자동으로 보내지 않음");
                return;
            }
            NSDictionary* json = nil;
            NSInteger status = [self send:@"POST" to:[self urlForName:address path:@"/api/pair"] body:@{@"pin": pin} timeout:5 json:&json];
            if (status == 200) {
                Log(LOG_I, @"Shadow: helper entered the pairing PIN");
                finish(YES, nil);
                return;
            }
            if ((status != 409 && status != 502) || [deadline timeIntervalSinceNow] <= 0) {
                Log(LOG_W, @"Shadow: helper did not enter the pairing PIN (HTTP %ld)", (long)status);
                finish(NO, status == 0 ? @"집 PC 도우미가 응답하지 않음" : [self messageFromJson:json fallback:[NSString stringWithFormat:@"도우미가 거절함(HTTP %ld)", (long)status]]);
                return;
            }
            sleep(1);
        }
    });
}

#pragma mark - Network

+ (BOOL) isTailnetUp {
    struct ifaddrs* list = NULL;
    if (getifaddrs(&list) != 0) {
        return NO;
    }
    BOOL found = NO;
    for (struct ifaddrs* ifa = list; ifa != NULL; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr == NULL || ifa->ifa_addr->sa_family != AF_INET || (ifa->ifa_flags & IFF_UP) == 0) {
            continue;
        }
        if (strncmp(ifa->ifa_name, kTunnelPrefix, strlen(kTunnelPrefix)) != 0) {
            continue;
        }
        if (ShadowIsTailnetAddress(ifa->ifa_addr)) {
            found = YES;
            break;
        }
    }
    freeifaddrs(list);
    return found;
}

+ (void) touchName:(NSString*)name {
    if (name.length == 0 || [self isIPAddress:name]) {
        return;
    }
    struct addrinfo hints = {0};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo* res = NULL;
    if (getaddrinfo(name.UTF8String, NULL, &hints, &res) == 0 && res != NULL) {
        freeaddrinfo(res);
    }
}

#pragma mark - Helper calls

+ (NSInteger) pingHost:(TemporaryHost*)host timeout:(NSTimeInterval)timeout {
    NSDictionary* json = nil;
    NSInteger status = [self send:@"GET" to:[self urlForHost:host path:@"/api/ping"] body:nil timeout:timeout json:&json];
    if (status == 200 && ![json[@"shadow"] isEqual:@"host"]) {
        // Something else answered on this port
        return 0;
    }
    return status;
}

+ (NSInteger) statusForHost:(TemporaryHost*)host json:(NSDictionary**)json {
    return [self send:@"GET" to:[self urlForHost:host path:@"/api/status"] body:nil timeout:5 json:json];
}

+ (NSInteger) prepareHost:(TemporaryHost*)host json:(NSDictionary**)json {
    NSInteger status = [self send:@"POST" to:[self urlForHost:host path:@"/api/prepare"] body:@{@"launch": @NO} timeout:kPrepareTimeout json:json];
    Log(LOG_I, @"Shadow: prepare returned HTTP %ld", (long)status);
    return status;
}

+ (NSInteger) quitAppOnHost:(TemporaryHost*)host {
    return [self send:@"POST" to:[self urlForHost:host path:@"/api/quit"] body:@{} timeout:8 json:nil];
}

+ (NSInteger) quitAppForName:(NSString*)name {
    return [self send:@"POST" to:[self urlForName:name path:@"/api/quit"] body:@{} timeout:8 json:nil];
}

+ (BOOL) isFullName:(NSString*)dns ofName:(NSString*)name {
    return dns.length > 0 && name.length > 0 && ShadowIsFullNameOf(dns.UTF8String, name.UTF8String);
}

+ (NSString*) fullNameForTypedAddress:(NSString*)typed {
    NSString* name = [[Utils addressPortStringToAddress:typed] lowercaseString];
    if (name.length == 0 || [name containsString:@"."] || [self isIPAddress:name]) {
        return typed;
    }
    [self touchName:name];
    NSDictionary* json = nil;
    if ([self send:@"GET" to:[self urlForName:name path:@"/api/status"] body:nil timeout:4 json:&json] != 200) {
        return typed;
    }
    NSString* dns = [json[@"dns"] isKindOfClass:[NSString class]] ? [json[@"dns"] lowercaseString] : nil;
    if (![self isFullName:dns ofName:name]) {
        return typed;
    }
    NSRange addressRange, portRange;
    if ([Utils parseAddressPortString:typed address:&addressRange port:&portRange] && portRange.location != NSNotFound) {
        return [Utils addressAndPortToAddressPortString:dns port:[Utils addressPortStringToPort:typed]];
    }
    return dns;
}

#pragma mark - Session state

+ (void) setLastPath:(NSString*)path {
    @synchronized (self) {
        lastPath = [path copy];
    }
}

+ (NSString*) lastPath {
    @synchronized (self) {
        return lastPath;
    }
}

+ (BOOL) lastPathIsRelay {
    NSString* path = [[self lastPath] lowercaseString];
    return [path containsString:@"derp"] || [path containsString:@"relay"];
}

+ (void) refreshPathForName:(NSString*)name timeout:(NSTimeInterval)timeout {
    NSDictionary* json = nil;
    if ([self send:@"GET" to:[self urlForName:name path:@"/api/status"] body:nil timeout:timeout json:&json] != 200) {
        return;
    }
    NSDictionary* me = [json[@"me"] isKindOfClass:[NSDictionary class]] ? json[@"me"] : nil;
    NSString* path = [me[@"path"] isKindOfClass:[NSString class]] ? me[@"path"] : nil;
    if (path.length > 0) {
        [self setLastPath:path];
    }
}

+ (void) setStreamHostName:(NSString*)name {
    @synchronized (self) {
        streamHostName = [name copy];
    }
}

+ (NSString*) streamHostName {
    @synchronized (self) {
        return streamHostName;
    }
}

+ (BOOL) gameMode {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kGameModeKey];
}

+ (void) setGameMode:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kGameModeKey];
}

+ (void) requestReconnect {
    @synchronized (self) {
        reconnectRequested = YES;
    }
}

+ (BOOL) takeReconnectRequest {
    @synchronized (self) {
        BOOL r = reconnectRequested;
        reconnectRequested = NO;
        return r;
    }
}

@end

#pragma mark - Connect panel

static NSString* const kStepTitles[] = { @"Tailscale 켜기", @"집 PC 확인", @"집 PC 준비", @"기기 등록", @"앱 실행", @"화면 열기" };
static const NSInteger kStepCount = 6;

@implementation ShadowConnectView {
    UIView* _card;
    UILabel* _title;
    NSMutableArray<UILabel*>* _marks;
    NSMutableArray<UILabel*>* _details;
    UILabel* _message;
    UIButton* _actionButton;
    UIButton* _cancelButton;
    void (^_action)(void);
}

- (instancetype) initWithHostName:(NSString*)name {
    self = [super initWithFrame:CGRectZero];
    if (self == nil) {
        return nil;
    }

    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    self.translatesAutoresizingMaskIntoConstraints = NO;

    _card = [[UIView alloc] init];
    _card.backgroundColor = [UIColor colorWithWhite:0.13 alpha:0.98];
    _card.layer.cornerRadius = 16;
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_card];

    _title = [[UILabel alloc] init];
    _title.text = [NSString stringWithFormat:@"%@에 연결 중", name ?: @"집 PC"];
    _title.textColor = [UIColor whiteColor];
    _title.font = [UIFont boldSystemFontOfSize:17];
    _title.adjustsFontSizeToFitWidth = YES;

    UIStackView* rows = [[UIStackView alloc] init];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 2;

    _marks = [NSMutableArray array];
    _details = [NSMutableArray array];
    for (NSInteger i = 0; i < kStepCount; i++) {
        UILabel* mark = [[UILabel alloc] init];
        mark.font = [UIFont boldSystemFontOfSize:15];
        mark.textAlignment = NSTextAlignmentCenter;
        [mark.widthAnchor constraintEqualToConstant:22].active = YES;

        UILabel* title = [[UILabel alloc] init];
        title.text = [NSString stringWithFormat:@"%ld %@", (long)i + 1, kStepTitles[i]];
        title.textColor = [UIColor colorWithWhite:0.92 alpha:1];
        title.font = [UIFont systemFontOfSize:15];
        [title setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [title setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UILabel* detail = [[UILabel alloc] init];
        detail.textColor = [UIColor colorWithWhite:0.65 alpha:1];
        detail.font = [UIFont systemFontOfSize:13];
        detail.textAlignment = NSTextAlignmentRight;
        detail.lineBreakMode = NSLineBreakByTruncatingTail;

        UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[mark, title, detail]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 8;
        row.alignment = UIStackViewAlignmentCenter;
        [row.heightAnchor constraintEqualToConstant:24].active = YES;
        [rows addArrangedSubview:row];

        [_marks addObject:mark];
        [_details addObject:detail];
        [self applyState:ShadowStepWaiting toMark:mark];
    }

    _message = [[UILabel alloc] init];
    _message.textColor = [UIColor whiteColor];
    _message.font = [UIFont systemFontOfSize:14];
    _message.numberOfLines = 0;
    _message.hidden = YES;

    _actionButton = [self makeButtonWithTitle:@"다시 시도" filled:YES];
    [_actionButton addTarget:self action:@selector(actionTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    _actionButton.hidden = YES;

    _cancelButton = [self makeButtonWithTitle:@"취소" filled:NO];
    [_cancelButton addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventPrimaryActionTriggered];

    UIStackView* buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_actionButton, _cancelButton]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 10;
    buttons.distribution = UIStackViewDistributionFillEqually;
    [buttons.heightAnchor constraintEqualToConstant:36].active = YES;

    UIStackView* content = [[UIStackView alloc] initWithArrangedSubviews:@[_title, rows, _message, buttons]];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 10;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [_card addSubview:content];

    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:18],
        [content.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-18],
        [content.topAnchor constraintEqualToAnchor:_card.topAnchor constant:14],
        [content.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-14],
        [_card.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_card.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_card.widthAnchor constraintEqualToConstant:380],
        [_card.heightAnchor constraintLessThanOrEqualToAnchor:self.heightAnchor constant:-8],
    ]];

    return self;
}

- (UIButton*) makeButtonWithTitle:(NSString*)title filled:(BOOL)filled {
    UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.layer.cornerRadius = 10;
    if (filled) {
        button.backgroundColor = [UIColor colorWithRed:0.20 green:0.55 blue:0.35 alpha:1];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    else {
        button.backgroundColor = [UIColor colorWithWhite:0.25 alpha:1];
        [button setTitleColor:[UIColor colorWithWhite:0.92 alpha:1] forState:UIControlStateNormal];
    }
    return button;
}

- (void) applyState:(ShadowStepState)state toMark:(UILabel*)mark {
    switch (state) {
        case ShadowStepWaiting:
            mark.text = @"·";
            mark.textColor = [UIColor colorWithWhite:0.5 alpha:1];
            break;
        case ShadowStepRunning:
            mark.text = @"…";
            mark.textColor = [UIColor colorWithRed:0.55 green:0.75 blue:1 alpha:1];
            break;
        case ShadowStepDone:
            mark.text = @"✓";
            mark.textColor = [UIColor colorWithRed:0.35 green:0.8 blue:0.5 alpha:1];
            break;
        case ShadowStepBlocked:
            mark.text = @"!";
            mark.textColor = [UIColor colorWithRed:1 green:0.6 blue:0.2 alpha:1];
            break;
    }
}

- (void) setStep:(NSInteger)index state:(ShadowStepState)state detail:(NSString*)detail {
    if (index < 0 || index >= kStepCount) {
        return;
    }
    [self applyState:state toMark:_marks[index]];
    _details[index].text = detail;
    // Stay above alerts and the loading frame that the main screen may present later
    [self.superview bringSubviewToFront:self];
}

- (void) showMessage:(NSString*)message {
    _message.text = message;
    _message.hidden = message.length == 0;
    _actionButton.hidden = YES;
    _action = nil;
}

- (void) showBlocked:(NSString*)message actionTitle:(NSString*)title action:(void (^)(void))action {
    _message.text = message;
    _message.hidden = message.length == 0;
    _action = [action copy];
    if (title != nil && action != nil) {
        [_actionButton setTitle:title forState:UIControlStateNormal];
        _actionButton.hidden = NO;
    }
    else {
        _actionButton.hidden = YES;
    }
    [_cancelButton setTitle:@"닫기" forState:UIControlStateNormal];
    [self.superview bringSubviewToFront:self];
}

- (void) actionTapped {
    void (^action)(void) = _action;
    if (action != nil) {
        action();
    }
}

- (void) cancelTapped {
    void (^cancel)(void) = self.onCancel;
    if (cancel != nil) {
        cancel();
    }
}

- (void) presentInWindow {
    UIWindow* window = nil;
    for (UIWindow* w in [UIApplication sharedApplication].windows) {
        if (w.isKeyWindow) {
            window = w;
        }
    }
    if (window == nil) {
        window = [UIApplication sharedApplication].windows.firstObject;
    }
    if (window == nil) {
        return;
    }
    [window addSubview:self];
    [NSLayoutConstraint activateConstraints:@[
        [self.leadingAnchor constraintEqualToAnchor:window.leadingAnchor],
        [self.trailingAnchor constraintEqualToAnchor:window.trailingAnchor],
        [self.topAnchor constraintEqualToAnchor:window.topAnchor],
        [self.bottomAnchor constraintEqualToAnchor:window.bottomAnchor],
    ]];
}

- (void) didMoveToWindow {
    [super didMoveToWindow];
    [self.superview bringSubviewToFront:self];
}

- (void) dismiss {
    [self removeFromSuperview];
}

@end
