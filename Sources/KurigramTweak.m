#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <string.h>

// KurigramTweak.dylib — Runtime tweak for Kurganium (iOS ARM64)
// Dynamically updates TelegramCore.ProfileMaskStore.maskUsername (16-byte Swift small string, up to 15 ASCII chars)
// Trigger: Shake device OR 3-finger double-tap anywhere in the app to open the "Kurganium — Copy Profile" popup.

static NSString *const kSavedMaskUsernameKey = @"kurganium.maskUsername.v1";

typedef void *(*MaskUsernameAddrFn)(void);
static MaskUsernameAddrFn gGetMaskUsernameAddr = NULL;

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

static void kurganium_presentUsernamePrompt(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = kurganium_topViewController();
        if (!top || [top isKindOfClass:[UIAlertController class]]) return;

        NSString *current = kurganium_readMaskUsername();
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"Kurganium — Copy Profile"
                             message:[NSString stringWithFormat:@"Текущий @username: @%@\nВведи новый (до 15 символов) — он подставится в профиль (аватар, ник, NFT, подарки):", current]
                      preferredStyle:UIAlertControllerStyleAlert];

        [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"например: tegaet";
            tf.text = current;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
        }];

        [alert addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Применить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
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
        kurganium_presentUsernamePrompt();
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

        // Restore previously saved username on launch
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kSavedMaskUsernameKey];
        if (saved.length > 0 && saved.length <= 15) {
            kurganium_writeMaskUsername(saved);
        }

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
