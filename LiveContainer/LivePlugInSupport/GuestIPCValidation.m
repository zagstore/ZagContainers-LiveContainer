#import "GuestIPCValidation.h"

BOOL LCIsGuestIPCValue(id value, NSUInteger depth) {
    if (depth > 24) return NO;
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSDate.class]) return YES;
    if ([value isKindOfClass:NSData.class]) return [value length] <= 8 * 1024 * 1024;
    if ([value isKindOfClass:NSArray.class]) {
        if ([value count] > 4096) return NO;
        for (id child in value) if (!LCIsGuestIPCValue(child, depth + 1)) return NO;
        return YES;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        if ([value count] > 4096) return NO;
        for (id key in value) {
            if (![key isKindOfClass:NSString.class] || !LCIsGuestIPCValue(value[key], depth + 1)) return NO;
        }
        return YES;
    }
    return NO;
}
