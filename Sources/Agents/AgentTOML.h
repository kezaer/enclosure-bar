#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Returns the registered command, and replacement text only when an edit is needed.
@interface EBCodexConfig : NSObject
+ (nullable NSDictionary<NSString *, NSString *> *)edit:(NSString *)source command:(NSString *)command
                                                 action:(NSString *)action error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
