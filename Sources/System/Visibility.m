#import "Visibility.h"
#import <dlfcn.h>
#import <AppKit/AppKit.h>

void EBActivateApp(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
}

// Resolve the macOS 27 menu bar service at runtime. Other visibility controls
// remain available if a future macOS version changes its interface.
@protocol EBConfiguration
- (instancetype)initWithAllowedSystemItems:(NSArray *)items allowedBundleIdentifiers:(NSArray *)apps;
@end
@protocol EBAssertion
- (void)activateWithConfiguration:(id)configuration completionHandler:(void (^)(NSError *))completion;
- (void)invalidate;
@end

@implementation EBVisibility {
    id<EBAssertion> _current;
    NSUInteger _generation;
}

+ (BOOL)isSupported {
    static void *framework;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        framework = dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY | RTLD_LOCAL);
    });
    Class assertion = NSClassFromString(@"MBAssessmentModeAssertion");
    return framework && [assertion instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
        && [assertion instancesRespondToSelector:@selector(invalidate)]
        && [NSClassFromString(@"MBAssessmentModeConfiguration") instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)];
}

- (void)applyAllowedApps:(NSArray<NSString *> *)apps completion:(void (^)(NSError *))completion {
    NSUInteger generation = ++_generation;
    NSError *(^failure)(NSString *) = ^(NSString *description) {
        return [NSError errorWithDomain:@"EnclosureBar.Visibility" code:1 userInfo:@{NSLocalizedDescriptionKey:description}];
    };
    if (![EBVisibility isSupported]) { completion(failure(@"This macOS version does not support hiding apps without a Menu Bar switch.")); return; }
    @try {
        NSMutableArray *systemItems = [NSMutableArray array];
        for (NSUInteger i = 0; i < 64; i++) [systemItems addObject:@(i)];
        id config = [(id<EBConfiguration>)[NSClassFromString(@"MBAssessmentModeConfiguration") alloc] initWithAllowedSystemItems:systemItems allowedBundleIdentifiers:apps];
        id<EBAssertion> next = [NSClassFromString(@"MBAssessmentModeAssertion") new];
        if (!next || !config) { completion(failure(@"macOS could not create a menu bar visibility rule.")); return; }
        __block BOOL finished = NO;
        void (^finish)(NSError *) = ^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (finished) return;
                finished = YES;
                if (error || generation != self->_generation) {
                    [next invalidate];
                } else {
                    [self->_current invalidate];
                    self->_current = next;
                }
                completion(error);
            });
        };
        [next activateWithConfiguration:config completionHandler:finish];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!finished) finish(failure(@"macOS did not confirm the menu bar visibility rule."));
        });
    } @catch (NSException *exception) {
        completion(failure(exception.reason ?: @"Menu bar visibility failed."));
    }
}

- (void)clear {
    ++_generation;
    [_current invalidate];
    _current = nil;
}
@end
