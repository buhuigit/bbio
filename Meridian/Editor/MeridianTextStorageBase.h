#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
// NSString primitives stay in Objective-C to avoid repeated Swift bridging during native layout.
@interface MeridianTextStorageBase : NSTextStorage
@property(nonatomic, readonly) NSString *nativeString;
- (void)replaceBackingCharactersInRange:(NSRange)range withString:(NSString *)text;
// 0=allowed, 1=invalid range, 2=document limit, 3=paragraph limit. Does not mutate text.
- (NSUInteger)replacementViolationInRange:(NSRange)range withString:(NSString *)text maximumDocumentUnits:(NSUInteger)documentUnits maximumParagraphUnits:(NSUInteger)paragraphUnits;
@end
NS_ASSUME_NONNULL_END
