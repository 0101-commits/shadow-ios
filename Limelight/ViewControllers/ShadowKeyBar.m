//
//  ShadowKeyBar.m
//  Moonlight
//

#import "ShadowKeyBar.h"

static const CGFloat kBarPadding = 12;
static const CGFloat kBarRadius = 20;
static const CGFloat kHeaderHeight = 44;
static const CGFloat kKeyHeight = 48;
static const CGFloat kKeyGap = 8;
static const CGFloat kKeyRadius = 10;
static const NSUInteger kKeysPerRow = 4;

@implementation ShadowKeyBar {
    void (^_sendKeys)(NSArray<NSNumber*>* keys);
    NSArray* _items;
}

static UIColor* ShadowColor(NSUInteger rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0 green:((rgb >> 8) & 0xFF) / 255.0 blue:(rgb & 0xFF) / 255.0 alpha:alpha];
}

static UIImage* ShadowColorImage(NSUInteger rgb) {
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1, 1)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        [ShadowColor(rgb, 1) setFill];
        [context fillRect:CGRectMake(0, 0, 1, 1)];
    }];
}

- (instancetype) initWithSendKeys:(void (^)(NSArray<NSNumber*>* keys))sendKeys {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _sendKeys = [sendKeys copy];
        _items = @[
            @[@"시작 메뉴", @"Win", @[@(SHADOW_VK_LWIN)]],
            @[@"바탕 화면", @"Win D", @[@(SHADOW_VK_LWIN), @('D')]],
            @[@"창 전환", @"Alt Tab", @[@(SHADOW_VK_MENU), @(SHADOW_VK_TAB)]],
            @[@"창 닫기", @"Alt F4", @[@(SHADOW_VK_MENU), @(SHADOW_VK_F4)]],
            @[@"복사", @"Ctrl C", @[@(SHADOW_VK_CONTROL), @('C')]],
            @[@"붙여넣기", @"Ctrl V", @[@(SHADOW_VK_CONTROL), @('V')]],
            @[@"작업 관리자", @"Ctrl Shift Esc", @[@(SHADOW_VK_CONTROL), @(SHADOW_VK_SHIFT), @(SHADOW_VK_ESCAPE)]],
            @[@"Esc", @"취소", @[@(SHADOW_VK_ESCAPE)]],
        ];
        [self buildContents];
    }
    return self;
}

- (void) buildContents {
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.backgroundColor = ShadowColor(0x1B1F27, 0.92);
    self.layer.cornerRadius = kBarRadius;

    UILabel* title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = @"키 보내기";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    title.accessibilityTraits |= UIAccessibilityTraitHeader;
    [self addSubview:title];

    UIButton* closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    closeButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [closeButton setTitle:@"닫기" forState:UIControlStateNormal];
    [closeButton setTitleColor:ShadowColor(0xAAB2BF, 1) forState:UIControlStateNormal];
    [closeButton setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
    [closeButton addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:closeButton];

    UIImage* keyImage = ShadowColorImage(0x343A45);
    UIImage* pressedImage = ShadowColorImage(0x566074);
    UIStackView* rows = [[UIStackView alloc] init];
    rows.translatesAutoresizingMaskIntoConstraints = NO;
    rows.axis = UILayoutConstraintAxisVertical;
    rows.distribution = UIStackViewDistributionFillEqually;
    rows.spacing = kKeyGap;
    UIStackView* row = nil;
    for (NSUInteger i = 0; i < _items.count; i++) {
        if (i % kKeysPerRow == 0) {
            row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.distribution = UIStackViewDistributionFillEqually;
            row.spacing = kKeyGap;
            [rows addArrangedSubview:row];
        }
        UIButton* key = [self keyButtonForItem:_items[i]];
        key.tag = i;
        [key setBackgroundImage:keyImage forState:UIControlStateNormal];
        [key setBackgroundImage:pressedImage forState:UIControlStateHighlighted];
        [key addTarget:self action:@selector(keyPressed:) forControlEvents:UIControlEventTouchUpInside];
        [key.heightAnchor constraintEqualToConstant:kKeyHeight].active = YES;
        [row addArrangedSubview:key];
    }
    [self addSubview:rows];

    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:kBarPadding + 4],
        [title.centerYAnchor constraintEqualToAnchor:self.topAnchor constant:kHeaderHeight / 2],
        [closeButton.topAnchor constraintEqualToAnchor:self.topAnchor],
        [closeButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [closeButton.heightAnchor constraintEqualToConstant:kHeaderHeight],
        [closeButton.widthAnchor constraintEqualToConstant:64],
        [rows.topAnchor constraintEqualToAnchor:self.topAnchor constant:kHeaderHeight],
        [rows.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:kBarPadding],
        [rows.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-kBarPadding],
        [rows.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-kBarPadding],
    ]];
}

- (UIButton*) keyButtonForItem:(NSArray*)item {
    NSMutableParagraphStyle* centered = [[NSMutableParagraphStyle alloc] init];
    centered.alignment = NSTextAlignmentCenter;
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc] initWithString:[item[0] stringByAppendingString:@"\n"] attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor whiteColor],
        NSParagraphStyleAttributeName: centered,
    }];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:item[1] attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: ShadowColor(0xAAB2BF, 1),
        NSParagraphStyleAttributeName: centered,
    }]];

    UIButton* key = [UIButton buttonWithType:UIButtonTypeCustom];
    key.titleLabel.numberOfLines = 2;
    key.layer.cornerRadius = kKeyRadius;
    key.clipsToBounds = YES;
    key.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", item[0], item[1]];
    [key setAttributedTitle:text forState:UIControlStateNormal];
    return key;
}

- (void) keyPressed:(UIButton*)key {
    if (_sendKeys != nil) {
        _sendKeys(_items[key.tag][2]);
    }
}

- (void) showInView:(UIView*)view {
    [view addSubview:self];
    // The full safe width on a phone, a readable width on an iPad
    NSLayoutConstraint* width = [self.widthAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.widthAnchor];
    width.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint* bottom = [self.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor];
    bottom.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        width,
        bottom,
        [self.widthAnchor constraintLessThanOrEqualToConstant:760],
        [self.widthAnchor constraintLessThanOrEqualToAnchor:view.widthAnchor constant:-2 * kKeyGap],
        [self.bottomAnchor constraintLessThanOrEqualToAnchor:view.bottomAnchor constant:-kKeyGap],
        [self.centerXAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.centerXAnchor],
    ]];
    self.alpha = 0;
    [UIView animateWithDuration:0.2 animations:^{
        self.alpha = 1;
    }];
}

- (void) close {
    [UIView animateWithDuration:0.2 animations:^{
        self.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

@end
