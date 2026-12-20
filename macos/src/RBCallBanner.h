#import <AppKit/AppKit.h>
#import "RBProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface RBCallBanner : NSObject

@property (nonatomic, copy, nullable) void (^onUserDismissBlock)(void);
@property (nonatomic, readonly) BOOL isVisible;

+ (void)previewSystemSoundNamed:(nullable NSString *)soundName;

- (void)showRingingEvent:(RBEvent *)event
               playSound:(BOOL)playSound
               soundName:(nullable NSString *)soundName
            hidePreviews:(BOOL)hidePreviews;
- (void)dismiss;

@end

NS_ASSUME_NONNULL_END
