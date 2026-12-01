#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
#import <math.h>

// KurigramTweak.dylib — Runtime tweak for Kurganium (iOS ARM64)
// 1. Dynamic TelegramCore.ProfileMaskStore.maskUsername switcher (up to 15 ASCII chars)
// 2. GPU-accelerated Scroll Motion Blur (CoreAnimation CAFilter gaussianBlur driven by scroll velocity)
// Trigger: 3-finger double-tap anywhere in the app to open the Kurganium menu.

static NSString *const kSavedMaskUsernameKey = @"kurganium.maskUsername.v1";
static NSString *const kMotionBlurEnabledKey = @"kurganium.motionBlur.v1";

typedef void *(*MaskUsernameAddrFn)(void);
static MaskUsernameAddrFn gGetMaskUsernameAddr = NULL;
static BOOL gMotionBlurEnabled = YES;

// Private CoreAnimation CAFilter interface for GPU-accelerated motion blur
@interface CAFilter : NSObject
+ (instancetype)filterWithType:(NSString *)type;
@property (copy) NSString *name;
@end

static NSString *kurganium_readMaskUsername(void) {
    if (!gGetMaskUsernameAddr) return @"";
    const uint8_t *slot = (const uint8_t *)gGetMaskUsernameAddr();
    if (!slot) return @"";
    uint8_t tag = slot[15];
    if ((tag & 0xF0) == 0xE0) {
        NSUInteger len = tag & 0x0F;
        if (len <= 15) {
            return [[NSString alloc] initWithBytes:slot length:len encoding:NSUTF8StringEncoding] ?: @"";
        }
    }
    return @"";
}

static BOOL kurganium_writeMaskUsername(NSString *rawInput) {
    if (!gGetMaskUsernameAddr) return NO;
    NSString *cleaned = [rawInput stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([cleaned hasPrefix:@"@"]) {
        cleaned = [cleaned substringFromIndex:1];
    }
    NSData *utf8 = [cleaned dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || utf8.length == 0 || utf8.length > 15) {
        return NO;
    }
    uint8_t *slot = (uint8_t *)gGetMaskUsernameAddr();
    if (!slot) return NO;

    memset(slot, 0, 16);
    memcpy(slot, utf8.bytes, utf8.length);
    slot[15] = (uint8_t)(0xE0 | (utf8.length & 0x0F));

    [[NSUserDefaults standardUserDefaults] setObject:cleaned forKey:kSavedMaskUsernameKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    return YES;
}

// --- Scroll Motion Blur (UIScrollView swizzle) ---
static const void *kLastOffsetYKey = &kLastOffsetYKey;
static const void *kLastTimeKey = &kLastTimeKey;
static const void *kBlurResetTokenKey = &kBlurResetTokenKey;

static void kurganium_setLayerBlur(CALayer *layer, CGFloat radius) {
    if (!layer) return;
    if (radius <= 0.05) {
        if (layer.filters.count > 0) {
            layer.filters = nil;
        }
        return;
    }
    Class caFilterClass = NSClassFromString(@"CAFilter");
    if (!caFilterClass) return;

    CAFilter *blur = nil;
    for (id f in layer.filters) {
        if ([[f valueForKey:@"name"] isEqualToString:@"kurganiumMotionBlur"]) {
            blur = f;
            break;
        }
    }
    if (!blur) {
        blur = [caFilterClass filterWithType:@"gaussianBlur"];
        if (!blur) return;
        [blur setValue:@"kurganiumMotionBlur" forKey:@"name"];
        [blur setValue:@YES forKey:@"inputNormalizeEdges"];
        layer.filters = @[blur];
    }
    [layer setValue:@(radius) forKeyPath:@"filters.kurganiumMotionBlur.inputRadius"];
}

static void (*orig_setContentOffset)(id, SEL, CGPoint) = NULL;

static void kurganium_setContentOffset(UIScrollView *self, SEL _cmd, CGPoint offset) {
    if (orig_setContentOffset) {
        orig_setContentOffset(self, _cmd, offset);
    }
    if (!gMotionBlurEnabled) {
        if (self.layer.filters.count > 0) {
            self.layer.filters = nil;
        }
        return;
    }
    // Only apply to large scrollable views (chat list, message list, settings)
    if (self.bounds.size.height < 260.0 || self.bounds.size.width < 200.0) {
        return;
    }

    CFTimeInterval now = CACurrentMediaTime();
    NSNumber *prevYNum = objc_getAssociatedObject(self, kLastOffsetYKey);
    NSNumber *prevTNum = objc_getAssociatedObject(self, kLastTimeKey);

    objc_setAssociatedObject(self, kLastOffsetYKey, @(offset.y), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kLastTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (!prevYNum || !prevTNum) return;

    double dt = now - prevTNum.doubleValue;
    if (dt <= 0.001 || dt > 0.25) {
        kurganium_setLayerBlur(self.layer, 0.0);
        return;
    }

    double dy = fabs(offset.y - prevYNum.doubleValue);
    double velocity = dy / dt; // points per second

    // Smoothly ramp blur radius from 0 (slow) up to 2.6px (fast flick)
    CGFloat radius = 0.0;
    if (velocity > 450.0) {
        radius = (CGFloat)fmin(2.6, (velocity - 450.0) / 1100.0);
    }
    kurganium_setLayerBlur(self.layer, radius);

    // Schedule clean reset to 0 after scrolling settles
    NSUInteger token = [objc_getAssociatedObject(self, kBlurResetTokenKey) unsignedIntegerValue] + 1;
    objc_setAssociatedObject(self, kBlurResetTokenKey, @(token), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak UIScrollView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIScrollView *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSUInteger curToken = [objc_getAssociatedObject(strongSelf, kBlurResetTokenKey) unsignedIntegerValue];
        if (curToken == token) {
            kurganium_setLayerBlur(strongSelf.layer, 0.0);
        }
    });
}

static void kurganium_installMotionBlurHook(void) {
    Method m = class_getInstanceMethod([UIScrollView class], @selector(setContentOffset:));
    if (m) {
        orig_setContentOffset = (void (*)(id, SEL, CGPoint))method_getImplementation(m);
        method_setImplementation(m, (IMP)kurganium_setContentOffset);
    }
}

// --- Kurganium Menu UI (3-finger double-tap) ---
static UIViewController *kurganium_topViewController(void) {
    UIWindow *keyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) {
                    keyWindow = w;
                    break;
                }
            }
        }
        if (keyWindow) break;
    }
    UIViewController *vc = keyWindow.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

static void kurganium_presentMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = kurganium_topViewController();
        if (!top || [top isKindOfClass:[UIAlertController class]]) return;

        NSString *current = kurganium_readMaskUsername();
        NSString *blurState = gMotionBlurEnabled ? @"ВКЛ" : @"ВЫКЛ";
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"Kurganium"
                             message:[NSString stringWithFormat:@"Copy Profile: @%@\nMotion Blur: %@\n\nВведи новый @username (до 15 символов):", current, blurState]
                      preferredStyle:UIAlertControllerStyleAlert];

        [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"например: tegaet";
            tf.text = current;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
        }];

        [alert addAction:[UIAlertAction actionWithTitle:@"Применить @username" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *val = alert.textFields.firstObject.text ?: @"";
            if (!kurganium_writeMaskUsername(val)) {
                UIAlertController *err = [UIAlertController
                    alertControllerWithTitle:@"Ошибка"
                                     message:@"Юзернейм должен быть от 1 до 15 латинских символов."
                              preferredStyle:UIAlertControllerStyleAlert];
                [err addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [top presentViewController:err animated:YES completion:nil];
            }
        }]];

        NSString *toggleTitle = gMotionBlurEnabled ? @"Выключить Motion Blur" : @"Включить Motion Blur";
        [alert addAction:[UIAlertAction actionWithTitle:toggleTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            gMotionBlurEnabled = !gMotionBlurEnabled;
            [[NSUserDefaults standardUserDefaults] setBool:gMotionBlurEnabled forKey:kMotionBlurEnabledKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }]];

        [alert addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
    });
}

@interface KurganiumGestureHandler : NSObject
+ (instancetype)shared;
- (void)handleTripleTap:(UITapGestureRecognizer *)gr;
@end

@implementation KurganiumGestureHandler
+ (instancetype)shared {
    static KurganiumGestureHandler *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [KurganiumGestureHandler new]; });
    return inst;
}
- (void)handleTripleTap:(UITapGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateRecognized) {
        kurganium_presentMenu();
    }
}
@end

static void kurganium_installGesture(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                        initWithTarget:[KurganiumGestureHandler shared]
                                action:@selector(handleTripleTap:)];
                    tap.numberOfTouchesRequired = 3;
                    tap.numberOfTapsRequired = 2;
                    tap.cancelsTouchesInView = NO;
                    [w addGestureRecognizer:tap];
                }
            }
        }
    });
}

__attribute__((constructor))
static void kurganium_init(void) {
    @autoreleasepool {
        gGetMaskUsernameAddr = (MaskUsernameAddrFn)dlsym(
            RTLD_DEFAULT,
            "$s12TelegramCore16ProfileMaskStoreC12maskUsernameSSvau"
        );

        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if ([ud objectForKey:kMotionBlurEnabledKey] != nil) {
            gMotionBlurEnabled = [ud boolForKey:kMotionBlurEnabledKey];
        } else {
            gMotionBlurEnabled = YES;
        }

        NSString *saved = [ud stringForKey:kSavedMaskUsernameKey];
        if (saved.length > 0 && saved.length <= 15) {
            kurganium_writeMaskUsername(saved);
        }

        kurganium_installMotionBlurHook();

        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                kurganium_installGesture();
            });
        }];
    }
}
