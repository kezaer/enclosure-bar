#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface EBVisibility : NSObject
+ (BOOL)isSupported;
- (void)applyAllowedApps:(NSArray<NSString *> *)apps completion:(void (^)(NSError *_Nullable))completion NS_SWIFT_NAME(apply(_:completion:));
- (void)clear;
@end
/// Brings this app to the front even while another app is active. The cooperative
/// -activate is refused in that case, which leaves Settings behind other windows.
void EBActivateApp(void);
NS_ASSUME_NONNULL_END

#import "../Agents/AgentTOML.h"
