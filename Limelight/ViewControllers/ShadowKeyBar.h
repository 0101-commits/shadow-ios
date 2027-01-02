//
//  ShadowKeyBar.h
//  Moonlight
//
//  Shadow: eight PC keys in two rows along the bottom of the stream. An action sheet
//  with nine lines had to scroll in landscape and covered the whole PC screen.
//

#import <UIKit/UIKit.h>

// Windows virtual key codes
#define SHADOW_VK_TAB     0x09
#define SHADOW_VK_SHIFT   0x10
#define SHADOW_VK_CONTROL 0x11
#define SHADOW_VK_MENU    0x12
#define SHADOW_VK_ESCAPE  0x1B
#define SHADOW_VK_LWIN    0x5B
#define SHADOW_VK_F4      0x73

@interface ShadowKeyBar : UIView

// sendKeys gets the keys to press together, in order. The bar stays open after a key
// so that copy and paste, or several window switches, can follow each other.
- (instancetype) initWithSendKeys:(void (^)(NSArray<NSNumber*>* keys))sendKeys;

// Adds the bar above everything else in the view, inside the safe area.
- (void) showInView:(UIView*)view;
- (void) close;

@end
