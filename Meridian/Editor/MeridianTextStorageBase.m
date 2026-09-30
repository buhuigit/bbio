#import "MeridianTextStorageBase.h"

static BOOL MeridianParagraphBoundary(unichar unit) {
    return unit == '\r' || unit == '\n' || unit == 0x2029;
}

@implementation MeridianTextStorageBase {
    NSMutableAttributedString *_backing;
}
- (instancetype)init {
    self = [super init];
    if (self) _backing = [[NSMutableAttributedString alloc] initWithString:@""];
    return self;
}
- (NSString *)string { return _backing.string; }
- (NSString *)nativeString { return _backing.string; }
- (NSUInteger)replacementViolationInRange:(NSRange)range withString:(NSString *)text maximumDocumentUnits:(NSUInteger)documentUnits maximumParagraphUnits:(NSUInteger)paragraphUnits {
    NSString *source = _backing.string;
    if (range.location > source.length || range.length > source.length - range.location) return 1;
    NSUInteger retained = source.length - range.length;
    if (retained > documentUnits || text.length > documentUnits - retained) return 2;
    NSUInteger count = 0;
    for (NSUInteger cursor = range.location; cursor > 0;) {
        if (MeridianParagraphBoundary([source characterAtIndex:--cursor])) break;
        if (++count > paragraphUnits) return 3;
    }
    for (NSUInteger cursor = 0; cursor < text.length; ++cursor) {
        if (MeridianParagraphBoundary([text characterAtIndex:cursor])) count = 0;
        else if (++count > paragraphUnits) return 3;
    }
    for (NSUInteger cursor = range.location + range.length; cursor < source.length; ++cursor) {
        if (MeridianParagraphBoundary([source characterAtIndex:cursor])) break;
        if (++count > paragraphUnits) return 3;
    }
    return 0;
}
- (NSDictionary<NSAttributedStringKey, id> *)attributesAtIndex:(NSUInteger)location effectiveRange:(NSRangePointer)range {
    return [_backing attributesAtIndex:location effectiveRange:range];
}
- (void)replaceBackingCharactersInRange:(NSRange)range withString:(NSString *)text {
    NSAssert([NSThread isMainThread], @"Text storage must stay on the main thread");
    [_backing replaceCharactersInRange:range withString:text];
}
- (void)replaceCharactersInRange:(NSRange)range withString:(NSString *)text {
    [self replaceBackingCharactersInRange:range withString:text];
    [self edited:NSTextStorageEditedCharacters range:range changeInLength:(NSInteger)text.length - (NSInteger)range.length];
}
- (void)setAttributes:(NSDictionary<NSAttributedStringKey, id> * _Nullable)attributes range:(NSRange)range {
    NSAssert([NSThread isMainThread], @"Text storage must stay on the main thread");
    [_backing setAttributes:attributes range:range];
    [self edited:NSTextStorageEditedAttributes range:range changeInLength:0];
}
@end
