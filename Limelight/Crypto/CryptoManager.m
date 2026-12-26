//
//  CryptoManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "CryptoManager.h"
#import "KeychainManager.h"
#import "Utils.h"

#include "Limelight.h"

#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <openssl/pem.h>

@implementation CryptoManager
static NSData* key = nil;
static NSData* cert = nil;

+ (NSData*) pemToDer:(NSData*)pemCertBytes {
    if (pemCertBytes == nil || [pemCertBytes length] == 0) {
        return nil;
    }

    BIO* bio = BIO_new_mem_buf([pemCertBytes bytes], (int)[pemCertBytes length]);
    if (bio == NULL) {
        return nil;
    }

    X509* x509 = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (x509 == NULL) {
        return nil;
    }

    bio = BIO_new(BIO_s_mem());
    if (bio == NULL) {
        X509_free(x509);
        return nil;
    }

    int writeResult = i2d_X509_bio(bio, x509);
    X509_free(x509);
    if (writeResult <= 0) {
        BIO_free(bio);
        return nil;
    }

    BUF_MEM* mem = NULL;
    BIO_get_mem_ptr(bio, &mem);
    if (mem == NULL || mem->length == 0) {
        BIO_free(bio);
        return nil;
    }

    NSData* ret = [[NSData alloc] initWithBytes:mem->data length:mem->length];
    BIO_free(bio);

    return ret;
}

+ (SecCertificateRef) createSecCertificateFromPem:(NSData*)pemCertBytes {
    NSData* derData = [CryptoManager pemToDer:pemCertBytes];
    if (derData == nil || derData.length == 0) {
        return NULL;
    }

    return SecCertificateCreateWithData(NULL, (__bridge CFDataRef)derData);
}

+ (NSData*) derToPem:(NSData*)derCertBytes {
    if (derCertBytes == nil || derCertBytes.length == 0) {
        return nil;
    }

    const unsigned char* p = (const unsigned char*)derCertBytes.bytes;
    X509* x509 = d2i_X509(NULL, &p, (long)derCertBytes.length);
    if (x509 == NULL) {
        return nil;
    }

    BIO* bio = BIO_new(BIO_s_mem());
    if (bio == NULL) {
        X509_free(x509);
        return nil;
    }

    int writeResult = PEM_write_bio_X509(bio, x509);
    X509_free(x509);
    if (writeResult != 1) {
        BIO_free(bio);
        return nil;
    }

    BUF_MEM* mem = NULL;
    BIO_get_mem_ptr(bio, &mem);
    if (mem == NULL || mem->length == 0) {
        BIO_free(bio);
        return nil;
    }

    NSData* pemData = [[NSData alloc] initWithBytes:mem->data length:mem->length];
    BIO_free(bio);
    return pemData;
}

+ (NSString*) pemStringFromDerCert:(NSData*)derCertBytes {
    NSData* pemData = [CryptoManager derToPem:derCertBytes];
    if (pemData == nil || pemData.length == 0) {
        return nil;
    }
    return [[NSString alloc] initWithData:pemData encoding:NSUTF8StringEncoding];
}

+ (BOOL) verifyCertChainPem:(NSString*)certChainPem forHostname:(NSString*)hostname {
    if (certChainPem.length == 0 || hostname.length == 0) {
        return NO;
    }

    NSData* pemData = [certChainPem dataUsingEncoding:NSUTF8StringEncoding];
    if (pemData.length == 0 || pemData.length > INT_MAX) {
        return NO;
    }

    BIO* bio = BIO_new_mem_buf(pemData.bytes, (int)pemData.length);
    if (bio == NULL) {
        return NO;
    }

    NSMutableArray* certs = [[NSMutableArray alloc] init];
    ERR_clear_error();
    for (;;) {
        X509* x509 = PEM_read_bio_X509(bio, NULL, NULL, NULL);
        if (x509 == NULL) {
            unsigned long err = ERR_peek_last_error();
            if (certs.count > 0 &&
                ERR_GET_LIB(err) == ERR_LIB_PEM &&
                ERR_GET_REASON(err) == PEM_R_NO_START_LINE) {
                ERR_clear_error();
                break;
            }
            ERR_clear_error();
            BIO_free(bio);
            return NO;
        }

        unsigned char* derBuf = NULL;
        int derLen = i2d_X509(x509, &derBuf);
        X509_free(x509);
        if (derLen <= 0 || derBuf == NULL) {
            OPENSSL_free(derBuf);
            BIO_free(bio);
            return NO;
        }

        NSData* derData = [NSData dataWithBytes:derBuf length:(NSUInteger)derLen];
        OPENSSL_free(derBuf);

        SecCertificateRef certRef = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)derData);
        if (certRef == NULL) {
            BIO_free(bio);
            return NO;
        }

        [certs addObject:(__bridge_transfer id)certRef];
    }
    BIO_free(bio);

    if (certs.count == 0) {
        return NO;
    }

    NSString* verifyHost = hostname;
    NSRange zoneRange = [verifyHost rangeOfString:@"%"];
    if (zoneRange.location != NSNotFound) {
        verifyHost = [verifyHost substringToIndex:zoneRange.location];
    }
    if (verifyHost.length == 0) {
        return NO;
    }

    SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef)verifyHost);
    if (policy == NULL) {
        return NO;
    }

    SecTrustRef trust = NULL;
    OSStatus createStatus = SecTrustCreateWithCertificates((__bridge CFArrayRef)certs, policy, &trust);
    CFRelease(policy);
    if (createStatus != errSecSuccess || trust == NULL) {
        Log(LOG_W, @"Failed to create SecTrust for %@ (%d)", verifyHost, (int)createStatus);
        if (trust != NULL) {
            CFRelease(trust);
        }
        return NO;
    }

    CFErrorRef trustError = NULL;
    bool trusted = SecTrustEvaluateWithError(trust, &trustError);
    if (!trusted) {
        Log(LOG_W, @"CA trust verification failed for %@: %@", verifyHost, (__bridge NSError*)trustError);
        if (trustError != NULL) {
            CFRelease(trustError);
        }
    }
    CFRelease(trust);
    return trusted ? YES : NO;
}

+ (NSString*) fetchVerifiedServerIdentityForAddress:(NSString*)addressPortString
                                          httpsPort:(unsigned short)httpsPort
                                          timeoutMs:(uint32_t)timeoutMs
                                             status:(int*)outStatus {
    if (outStatus != NULL) {
        *outStatus = LI_SID_FAILED;
    }

    NSString* address = [Utils addressPortStringToAddress:addressPortString];
    if (address.length == 0 || httpsPort == 0) {
        return nil;
    }

    NSData* clientCertData = [CryptoManager readCertFromFile];
    NSData* clientKeyData = [CryptoManager readKeyFromFile];
    NSString* clientCertPem = clientCertData.length > 0 ? [[NSString alloc] initWithData:clientCertData encoding:NSUTF8StringEncoding] : nil;
    NSString* clientKeyPem = clientKeyData.length > 0 ? [[NSString alloc] initWithData:clientKeyData encoding:NSUTF8StringEncoding] : nil;
    if (clientCertPem.length == 0 || clientKeyPem.length == 0) {
        Log(LOG_E, @"Missing client certificate or private key for server identity verification");
        return nil;
    }

    SERVER_IDENTITY_CONFIG config = { 0 };
    config.address = [address UTF8String];
    config.httpsPort = httpsPort;
    config.timeoutMs = timeoutMs;
    config.clientCertPem = [clientCertPem UTF8String];
    config.clientKeyPem = [clientKeyPem UTF8String];

    PSERVER_IDENTITY rawId = NULL;
    int status = LiFetchServerIdentity(&config, &rawId);
    if (outStatus != NULL) {
        *outStatus = status;
    }

    NSString* verifiedServerId = nil;
    if (status == LI_SID_OK && rawId != NULL && rawId->serverId != NULL) {
        verifiedServerId = [NSString stringWithUTF8String:rawId->serverId];
    } else if (status == LI_SID_VERIFY_TRUST && rawId != NULL && rawId->serverId != NULL && rawId->peerCertChainPem != NULL) {
        NSString* chainPem = [NSString stringWithUTF8String:rawId->peerCertChainPem];
        if ([CryptoManager verifyCertChainPem:chainPem forHostname:address]) {
            verifiedServerId = [NSString stringWithUTF8String:rawId->serverId];
        }
    }

    LiFreeServerIdentity(rawId);
    return verifiedServerId;
}

+ (NSString*) computeSelfSignedServerIdFromDerCert:(NSData*)derCertBytes {
    NSString* pemString = [CryptoManager pemStringFromDerCert:derCertBytes];
    if (pemString.length == 0) {
        return nil;
    }

    PSERVER_IDENTITY rawId = NULL;
    int status = LiComputeServerIdentityFromCert([pemString UTF8String], NULL, 0, &rawId);
    NSString* serverId = nil;
    if (status == LI_SID_OK && rawId != NULL && rawId->serverId != NULL) {
        serverId = [NSString stringWithUTF8String:rawId->serverId];
    }

    LiFreeServerIdentity(rawId);
    return serverId;
}

+ (BOOL) derCert:(NSData*)peerCertDer matchesPinnedSelfSignedDerCert:(NSData*)expectedCertDer {
    if (peerCertDer.length == 0 || expectedCertDer.length == 0) {
        return NO;
    }
    if ([peerCertDer isEqualToData:expectedCertDer]) {
        return YES;
    }

    NSString* expectedSpkiId = [CryptoManager computeSelfSignedServerIdFromDerCert:expectedCertDer];
    if (expectedSpkiId.length == 0) {
        return NO;
    }
    NSString* peerSpkiId = [CryptoManager computeSelfSignedServerIdFromDerCert:peerCertDer];
    return peerSpkiId.length > 0 && [expectedSpkiId isEqualToString:peerSpkiId];
}

+ (BOOL) legacyPairedDerCert:(NSData*)derCertBytes
             matchesIdentity:(NSString*)verifiedServerId
                  forAddress:(NSString*)addressPortString
                   httpsPort:(unsigned short)httpsPort {
    if (derCertBytes.length == 0) {
        return YES;
    }
    if (verifiedServerId.length == 0) {
        return NO;
    }

    NSString* pemString = [CryptoManager pemStringFromDerCert:derCertBytes];
    NSString* address = [Utils addressPortStringToAddress:addressPortString];
    if (pemString.length == 0) {
        return NO;
    }

    PSERVER_IDENTITY rawId = NULL;
    int status = LiComputeServerIdentityFromCert([pemString UTF8String],
                                                 address.length > 0 ? [address UTF8String] : NULL,
                                                 httpsPort,
                                                 &rawId);
    BOOL matches = (status == LI_SID_OK || status == LI_SID_VERIFY_TRUST) &&
                   rawId != NULL &&
                   rawId->serverId != NULL &&
                   [[NSString stringWithUTF8String:rawId->serverId] isEqualToString:verifiedServerId];
    LiFreeServerIdentity(rawId);
    return matches;
}

+ (NSData*) pemFromSecCertificate:(SecCertificateRef)certRef {
    if (certRef == NULL) {
        return nil;
    }

    NSData* derData = (__bridge_transfer NSData*)SecCertificateCopyData(certRef);
    return [CryptoManager derToPem:derData];
}

+ (SecKeyRef) createSecKeyFromPem:(NSData*)pemKeyBytes {
    if (pemKeyBytes == nil || pemKeyBytes.length == 0) {
        return NULL;
    }

    BIO* bio = BIO_new_mem_buf(pemKeyBytes.bytes, (int)pemKeyBytes.length);
    if (bio == NULL) {
        return NULL;
    }

    EVP_PKEY* pkey = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (pkey == NULL) {
        return NULL;
    }

    if (EVP_PKEY_base_id(pkey) != EVP_PKEY_RSA) {
        Log(LOG_E, @"Unsupported client private key type: %d", EVP_PKEY_base_id(pkey));
        EVP_PKEY_free(pkey);
        return NULL;
    }

    BIO* derBio = BIO_new(BIO_s_mem());
    if (derBio == NULL) {
        EVP_PKEY_free(pkey);
        return NULL;
    }

    int writeResult = i2d_PrivateKey_bio(derBio, pkey);
    EVP_PKEY_free(pkey);
    if (writeResult <= 0) {
        BIO_free(derBio);
        return NULL;
    }

    BUF_MEM* mem = NULL;
    BIO_get_mem_ptr(derBio, &mem);
    if (mem == NULL || mem->length == 0) {
        BIO_free(derBio);
        return NULL;
    }

    NSData* derData = [[NSData alloc] initWithBytes:mem->data length:mem->length];
    BIO_free(derBio);

    NSDictionary* attributes = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
    };

    CFErrorRef error = NULL;
    SecKeyRef keyRef = SecKeyCreateWithData((__bridge CFDataRef)derData,
                                            (__bridge CFDictionaryRef)attributes,
                                            &error);
    if (keyRef == NULL) {
        Log(LOG_E, @"Failed to create SecKeyRef from private key: %@", (__bridge NSError*)error);
        if (error != NULL) {
            CFRelease(error);
        }
    }

    return keyRef;
}

+ (NSData*) pemFromSecKey:(SecKeyRef)keyRef {
    if (keyRef == NULL) {
        return nil;
    }

    NSDictionary* attrs = (__bridge_transfer NSDictionary*)SecKeyCopyAttributes(keyRef);
    if (![attrs[(__bridge id)kSecAttrKeyType] isEqual:(__bridge id)kSecAttrKeyTypeRSA]) {
        Log(LOG_E, @"Unsupported SecKeyRef type in Keychain: %@", attrs[(__bridge id)kSecAttrKeyType]);
        return nil;
    }

    CFErrorRef error = NULL;
    NSData* derData = (__bridge_transfer NSData*)SecKeyCopyExternalRepresentation(keyRef, &error);
    if (derData == nil || derData.length == 0) {
        Log(LOG_E, @"Failed to export SecKeyRef external representation: %@", (__bridge NSError*)error);
        if (error != NULL) {
            CFRelease(error);
        }
        return nil;
    }

    const unsigned char* p = (const unsigned char*)derData.bytes;
    EVP_PKEY* pkey = d2i_PrivateKey(EVP_PKEY_RSA, NULL, &p, (long)derData.length);
    if (pkey == NULL) {
        return nil;
    }

    BIO* pemBio = BIO_new(BIO_s_mem());
    if (pemBio == NULL) {
        EVP_PKEY_free(pkey);
        return nil;
    }

    int writeResult = PEM_write_bio_PrivateKey(pemBio, pkey, NULL, NULL, 0, NULL, NULL);
    EVP_PKEY_free(pkey);
    if (writeResult != 1) {
        BIO_free(pemBio);
        return nil;
    }

    BUF_MEM* mem = NULL;
    BIO_get_mem_ptr(pemBio, &mem);
    if (mem == NULL || mem->length == 0) {
        BIO_free(pemBio);
        return nil;
    }

    NSData* pemData = [[NSData alloc] initWithBytes:mem->data length:mem->length];
    BIO_free(pemBio);
    return pemData;
}

+ (NSData*) readCertFromFile {
    @synchronized(self) {
        if (cert == nil) {
            [CryptoManager generateKeyPairUsingSSL];
        }
        return cert;
    }
}

+ (NSData*) readKeyFromFile {
    @synchronized(self) {
        if (key == nil) {
            [CryptoManager generateKeyPairUsingSSL];
        }
        return key;
    }
}

+ (SecIdentityRef) copyClientIdentity {
    @synchronized(self) {
        if (cert == nil || key == nil) {
            [CryptoManager generateKeyPairUsingSSL];
        }
        OSStatus status = errSecSuccess;
        return [KeychainManager copyClientIdentity:&status];
    }
}

+ (void) generateKeyPairUsingSSL {
    @synchronized(self) {
        if (cert != nil && key != nil) {
            return;
        }

        OSStatus status = errSecSuccess;
        SecIdentityRef identity = [KeychainManager copyClientIdentity:&status];
        if (identity != NULL) {
            SecCertificateRef certRef = NULL;
            SecKeyRef keyRef = NULL;
            OSStatus certStatus = SecIdentityCopyCertificate(identity, &certRef);
            OSStatus keyStatus = SecIdentityCopyPrivateKey(identity, &keyRef);
            CFRelease(identity);

            NSData* certPem = (certStatus == errSecSuccess && certRef != NULL) ? [CryptoManager pemFromSecCertificate:certRef] : nil;
            NSData* keyPem = (keyStatus == errSecSuccess && keyRef != NULL) ? [CryptoManager pemFromSecKey:keyRef] : nil;

            if (certRef != NULL) {
                CFRelease(certRef);
            }
            if (keyRef != NULL) {
                CFRelease(keyRef);
            }

            if (certPem.length > 0 && keyPem.length > 0) {
                cert = certPem;
                key = keyPem;
            } else {
                Log(LOG_E, @"Failed to export client keypair from Keychain identity (cert=%d, key=%d)",
                    (int)certStatus, (int)keyStatus);
            }
            return;
        }

        if (status != errSecSuccess && status != errSecItemNotFound) {
            Log(LOG_E, @"Keychain unavailable while checking client identity (%d)", (int)status);
            return;
        }

        Log(LOG_I, @"Generating Certificate... ");
        PCLIENT_KEYPAIR keyPair = LiGenerateClientKeyPair(NULL);
        if (keyPair == NULL || keyPair->clientCertPem == NULL || keyPair->clientKeyPem == NULL) {
            Log(LOG_E, @"Failed to generate client keypair");
            LiFreeClientKeyPair(keyPair);
            return;
        }

        NSData* certData = [NSData dataWithBytes:keyPair->clientCertPem length:strlen(keyPair->clientCertPem)];
        NSData* keyData = [NSData dataWithBytes:keyPair->clientKeyPem length:strlen(keyPair->clientKeyPem)];
        LiFreeClientKeyPair(keyPair);

        SecCertificateRef certRef = [CryptoManager createSecCertificateFromPem:certData];
        SecKeyRef keyRef = [CryptoManager createSecKeyFromPem:keyData];
        if (certRef == NULL || keyRef == NULL) {
            Log(LOG_E, @"Failed to convert generated client keypair to Keychain objects");
            if (certRef != NULL) {
                CFRelease(certRef);
            }
            if (keyRef != NULL) {
                CFRelease(keyRef);
            }
            return;
        }

        BOOL saved = [KeychainManager writeClientCertificate:certRef privateKey:keyRef];
        CFRelease(certRef);
        CFRelease(keyRef);

        if (saved) {
            Log(LOG_I, @"Certificate created");
        } else {
            Log(LOG_E, @"Failed to store client keypair in Keychain");
        }

        cert = certData;
        key = keyData;
    }
}

@end
