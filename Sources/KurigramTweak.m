#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

// KurigramTweak.dylib — Runtime tweak for Kurigram (iOS ARM64)
// Features:
//  1. Resolves ProfileMaskStore symbols from TelegramCoreFramework
//  2. Hooks chat message input/display for:
//     - `gift <Slug>-<Number> <Caption>` (gift with custom caption)
//     - `copy <username>` (visually clone target profile via ProfileMaskStore)

static NSRegularExpression *kGiftWithCaptionRegex = nil;
static NSRegularExpression *kCopyCommandRegex = nil;

static void kurigram_log(NSString *msg) {
    NSLog(@"[KurigramTweak] %@", msg);
}

__attribute__((constructor))
static void kurigram_init(void) {
    @autoreleasepool {
        NSError *err = nil;
        kGiftWithCaptionRegex = [NSRegularExpression
            regularExpressionWithPattern:@"^gift\\s+([A-Za-z0-9]+-[0-9]+)(?:\\s+(.+))?$"
                                 options:NSRegularExpressionCaseInsensitive
                                   error:&err];
        kCopyCommandRegex = [NSRegularExpression
            regularExpressionWithPattern:@"^copy\\s+@?([A-Za-z0-9_]{3,32})$"
                                 options:NSRegularExpressionCaseInsensitive
                                   error:&err];

        void *symShared = dlsym(RTLD_DEFAULT, "$s12TelegramCore16ProfileMaskStoreC6sharedACvau");
        void *symAddMask = dlsym(RTLD_DEFAULT, "$s12TelegramCore16ProfileMaskStoreC03addD06peerId8maskPeery7Postbox0jH0V_AA06EngineJ0OtF");
        void *symGiftDisplay = dlsym(RTLD_DEFAULT, "$s10TelegramUI29profileMaskGiftDisplayMessage_7context7Postbox0G0CSgAF_14AccountContextAH_ptF");

        kurigram_log([NSString stringWithFormat:@"Loaded! shared=%p addMask=%p giftDisplay=%p",
                      symShared, symAddMask, symGiftDisplay]);
    }
}
