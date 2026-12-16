//
//  KeychainManager.m
//  Moonlight
//
//  Created by Moonlight Stream on 12/15/26.
//  Copyright © 2026 Moonlight Stream. All rights reserved.
//

#import "KeychainManager.h"

static NSString* const KEYCHAIN_SERVICE = @"com.moonlight-stream.Moonlight";
static NSString* const KEYCHAIN_INITIALIZED_KEY = @"hasInitializedKeychain";
static NSString* const KEYCHAIN_UNIQUE_ID_KEY = @"uniqueId";

@implementation KeychainManager

+ (void) ensureInitialized {
    @synchronized(self) {
        static BOOL initialized = NO;
        if (initialized) {
            return;
        }

        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (![defaults boolForKey:KEYCHAIN_INITIALIZED_KEY]) {
            NSDictionary* query = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrService: KEYCHAIN_SERVICE,
            };
            OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
            if (status == errSecSuccess) {
                Log(LOG_I, @"Cleared stale Keychain items on fresh install");
            } else if (status != errSecItemNotFound) {
                Log(LOG_E, @"Failed to clear stale Keychain items on fresh install: %d", (int)status);
                return;
            }

            [defaults setBool:YES forKey:KEYCHAIN_INITIALIZED_KEY];
        }

        initialized = YES;
    }
}

+ (NSString*) readUniqueId:(OSStatus*)outStatus {
    [KeychainManager ensureInitialized];

    NSDictionary* query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: KEYCHAIN_SERVICE,
        (__bridge id)kSecAttrAccount: KEYCHAIN_UNIQUE_ID_KEY,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };

    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (outStatus != NULL) {
        *outStatus = status;
    }

    if (status == errSecSuccess) {
        id obj = (__bridge_transfer id)result;
        if ([obj isKindOfClass:[NSData class]]) {
            NSData* data = (NSData*)obj;
            if (data.length > 0) {
                NSString* uniqueId = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                return uniqueId.length > 0 ? uniqueId : nil;
            }
        }
        return nil;
    }

    if (result != NULL) {
        CFRelease(result);
    }

    if (status != errSecItemNotFound) {
        Log(LOG_E, @"Keychain read failed for uniqueId: %d", (int)status);
    }

    return nil;
}

+ (BOOL) writeUniqueId:(NSString*)uniqueId {
    if (uniqueId.length == 0) {
        return NO;
    }

    NSData* data = [uniqueId dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) {
        return NO;
    }

    [KeychainManager ensureInitialized];

    NSDictionary* attributes = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: KEYCHAIN_SERVICE,
        (__bridge id)kSecAttrAccount: KEYCHAIN_UNIQUE_ID_KEY,
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
    };

    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)attributes, NULL);
    if (status == errSecDuplicateItem) {
        NSDictionary* query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: KEYCHAIN_SERVICE,
            (__bridge id)kSecAttrAccount: KEYCHAIN_UNIQUE_ID_KEY,
        };
        NSDictionary* update = @{
            (__bridge id)kSecValueData: data,
            (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
        };
        status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
    }

    if (status != errSecSuccess) {
        Log(LOG_E, @"Keychain write failed for uniqueId: %d", (int)status);
        return NO;
    }

    return YES;
}

@end
