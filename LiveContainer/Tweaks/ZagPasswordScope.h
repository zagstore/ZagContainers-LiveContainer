// SPDX-License-Identifier: AGPL-3.0-or-later
// Cooperative password separation for Zag guests sharing one iOS access group.
// The runtime sets HOME to the selected profile before installing these hooks.
#import <Foundation/Foundation.h>
#import <Security/Security.h>

static NSString *zagPrefix;

static NSString *ZagPasswordField(NSDictionary *query) {
    id kind = query[(__bridge id)kSecClass];
    if ([kind isEqual:(__bridge id)kSecClassGenericPassword]) return (__bridge id)kSecAttrService;
    if ([kind isEqual:(__bridge id)kSecClassInternetPassword]) return (__bridge id)kSecAttrServer;
    return nil;
}

static NSDictionary *ZagScoped(NSDictionary *source, NSString *field, BOOL update) {
    if (!zagPrefix || source[(__bridge id)kSecValuePersistentRef] || source[(__bridge id)kSecMatchItemList]) return nil;
    NSMutableDictionary *copy = source.mutableCopy;
    [copy removeObjectForKey:(__bridge id)kSecAttrAccessGroup];
    id value = copy[field];
    if (value && ![value isKindOfClass:NSString.class]) return nil;
    if (value || !update) {
        // An account-only lookup matches the default service, never all services.
        if (!value && !copy[(__bridge id)kSecAttrAccount]) return nil;
        copy[field] = [zagPrefix stringByAppendingString:value ?: @""];
    }
    return copy;
}

static id ZagUnscope(id result, NSString *field) {
    if ([result isKindOfClass:NSArray.class]) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in result) [items addObject:ZagUnscope(item, field)];
        return items.copy;
    }
    if (![result isKindOfClass:NSDictionary.class]) return result;
    NSString *value = result[field];
    if (![value hasPrefix:zagPrefix]) return result;
    NSMutableDictionary *copy = [result mutableCopy];
    copy[field] = [value substringFromIndex:zagPrefix.length];
    return copy.copy;
}

static OSStatus ZagPasswordRead(CFDictionaryRef input, CFTypeRef *result, BOOL adding) {
    NSDictionary *query = (__bridge NSDictionary *)input;
    NSString *field = ZagPasswordField(query);
    if (!field) {
        if (!query[(__bridge id)kSecClass]) return errSecParam;
        return adding ? orig_SecItemAdd(input, result) : orig_SecItemCopyMatching(input, result);
    }
    NSDictionary *scoped = ZagScoped(query, field, NO);
    if (!scoped) return errSecParam;
    OSStatus status = adding ? orig_SecItemAdd((__bridge CFDictionaryRef)scoped, result)
                             : orig_SecItemCopyMatching((__bridge CFDictionaryRef)scoped, result);
    if (status == errSecSuccess && result && *result && [query[(__bridge id)kSecReturnAttributes] boolValue]) {
        id raw = CFBridgingRelease(*result);
        *result = CFBridgingRetain(ZagUnscope(raw, field));
    }
    return status;
}

static OSStatus ZagPasswordWrite(CFDictionaryRef input, CFDictionaryRef changes) {
    NSDictionary *query = (__bridge NSDictionary *)input;
    NSString *field = ZagPasswordField(query);
    if (!field) {
        if (!query[(__bridge id)kSecClass]) return errSecParam;
        return changes ? orig_SecItemUpdate(input, changes) : orig_SecItemDelete(input);
    }
    NSDictionary *scoped = ZagScoped(query, field, NO);
    if (!scoped) return errSecParam;
    if (!changes) return orig_SecItemDelete((__bridge CFDictionaryRef)scoped);
    NSDictionary *update = ZagScoped((__bridge NSDictionary *)changes, field, YES);
    if (!update) return errSecParam;
    return orig_SecItemUpdate((__bridge CFDictionaryRef)scoped, (__bridge CFDictionaryRef)update);
}
