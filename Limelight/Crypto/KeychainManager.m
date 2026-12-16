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
static NSString* const KEYCHAIN_CLIENT_CERT_LABEL = @"com.moonlight-stream.Moonlight.client";
static NSString* const KEYCHAIN_CLIENT_KEY_TAG = @"com.moonlight-stream.Moonlight.client.key";

@implementation KeychainManager

+ (NSData*) clientKeyTag {
    return [KEYCHAIN_CLIENT_KEY_TAG dataUsingEncoding:NSUTF8StringEncoding];
}

+ (OSStatus) deleteClientKeyPairItems:(BOOL*)outDeletedAny {
    NSDictionary* certQuery = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassCertificate,
        (__bridge id)kSecAttrLabel: KEYCHAIN_CLIENT_CERT_LABEL,
    };
    OSStatus certStatus = SecItemDelete((__bridge CFDictionaryRef)certQuery);

    NSDictionary* keyQuery = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassKey,
        (__bridge id)kSecAttrApplicationTag: [KeychainManager clientKeyTag],
    };
    OSStatus keyStatus = SecItemDelete((__bridge CFDictionaryRef)keyQuery);

    if (outDeletedAny != NULL) {
        *outDeletedAny = (certStatus == errSecSuccess || keyStatus == errSecSuccess);
    }

    if (certStatus != errSecSuccess && certStatus != errSecItemNotFound) {
        return certStatus;
    }
    if (keyStatus != errSecSuccess && keyStatus != errSecItemNotFound) {
        return keyStatus;
    }

    return errSecSuccess;
}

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
            if (status != errSecSuccess && status != errSecItemNotFound) {
                Log(LOG_E, @"Failed to clear stale Keychain items on fresh install: %d", (int)status);
                return;
            }

            BOOL deletedKeyPair = NO;
            OSStatus keyPairStatus = [KeychainManager deleteClientKeyPairItems:&deletedKeyPair];
            if (keyPairStatus != errSecSuccess) {
                Log(LOG_E, @"Failed to clear stale client keypair from Keychain on fresh install: %d", (int)keyPairStatus);
                return;
            }

            if (status == errSecSuccess || deletedKeyPair) {
                Log(LOG_I, @"Cleared stale Keychain items on fresh install");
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

+ (SecIdentityRef) copyClientIdentityInternal:(OSStatus*)outStatus {
    NSDictionary* query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassIdentity,
        (__bridge id)kSecAttrLabel: KEYCHAIN_CLIENT_CERT_LABEL,
        (__bridge id)kSecAttrApplicationTag: [KeychainManager clientKeyTag],
        (__bridge id)kSecReturnRef: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };

    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (outStatus != NULL) {
        *outStatus = status;
    }

    if (status == errSecSuccess && result != NULL && CFGetTypeID(result) == SecIdentityGetTypeID()) {
        return (SecIdentityRef)result;
    }

    if (result != NULL) {
        CFRelease(result);
    }

    if (status != errSecSuccess && status != errSecItemNotFound) {
        Log(LOG_E, @"Keychain read failed for client identity: %d", (int)status);
    }

    return NULL;
}

+ (SecIdentityRef) copyClientIdentity:(OSStatus*)outStatus {
    [KeychainManager ensureInitialized];
    return [KeychainManager copyClientIdentityInternal:outStatus];
}

+ (BOOL) writeClientCertificate:(SecCertificateRef)cert privateKey:(SecKeyRef)key {
    if (cert == NULL || key == NULL) {
        return NO;
    }

    [KeychainManager ensureInitialized];

    OSStatus deleteStatus = [KeychainManager deleteClientKeyPairItems:NULL];
    if (deleteStatus != errSecSuccess) {
        Log(LOG_E, @"Failed to clear existing client keypair from Keychain: %d", (int)deleteStatus);
        return NO;
    }

    NSDictionary* certAttrs = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassCertificate,
        (__bridge id)kSecValueRef: (__bridge id)cert,
        (__bridge id)kSecAttrLabel: KEYCHAIN_CLIENT_CERT_LABEL,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
    };

    OSStatus certStatus = SecItemAdd((__bridge CFDictionaryRef)certAttrs, NULL);
    if (certStatus == errSecDuplicateItem) {
        NSDictionary* dupCertQuery = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassCertificate,
            (__bridge id)kSecValueRef: (__bridge id)cert,
        };
        SecItemDelete((__bridge CFDictionaryRef)dupCertQuery);
        certStatus = SecItemAdd((__bridge CFDictionaryRef)certAttrs, NULL);
    }
    if (certStatus != errSecSuccess) {
        Log(LOG_E, @"Keychain write failed for client certificate: %d", (int)certStatus);
        return NO;
    }

    // Leave kSecAttrApplicationLabel unset so Security computes the public key SHA-1
    // hash automatically and pairs it with the certificate's kSecAttrPublicKeyHash.
    NSDictionary* keyAttrs = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassKey,
        (__bridge id)kSecValueRef: (__bridge id)key,
        (__bridge id)kSecAttrApplicationTag: [KeychainManager clientKeyTag],
        (__bridge id)kSecAttrLabel: KEYCHAIN_CLIENT_CERT_LABEL,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
    };

    OSStatus keyStatus = SecItemAdd((__bridge CFDictionaryRef)keyAttrs, NULL);
    if (keyStatus == errSecDuplicateItem) {
        NSDictionary* dupKeyQuery = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassKey,
            (__bridge id)kSecValueRef: (__bridge id)key,
        };
        SecItemDelete((__bridge CFDictionaryRef)dupKeyQuery);
        keyStatus = SecItemAdd((__bridge CFDictionaryRef)keyAttrs, NULL);
    }
    if (keyStatus != errSecSuccess) {
        Log(LOG_E, @"Keychain write failed for client private key: %d", (int)keyStatus);
        [KeychainManager deleteClientKeyPairItems:NULL];
        return NO;
    }

    OSStatus verifyStatus = errSecSuccess;
    SecIdentityRef verifiedIdentity = [KeychainManager copyClientIdentityInternal:&verifyStatus];
    if (verifiedIdentity == NULL) {
        Log(LOG_E, @"Failed to verify synthesized client identity in Keychain: %d", (int)verifyStatus);
        [KeychainManager deleteClientKeyPairItems:NULL];
        return NO;
    }

    CFRelease(verifiedIdentity);
    return YES;
}

@end
