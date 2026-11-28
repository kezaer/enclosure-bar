#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface EBVisibility : NSObject
+ (BOOL)isSupported;
- (void)applyAllowedApps:(NSArray<NSString *> *)apps completion:(void (^)(NSError *_Nullable))completion NS_SWIFT_NAME(apply(_:completion:));
- (void)clear;
@end
NS_ASSUME_NONNULL_END
