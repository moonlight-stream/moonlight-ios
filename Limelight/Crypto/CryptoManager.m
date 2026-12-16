//
//  CryptoManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "CryptoManager.h"
#import "KeychainManager.h"

#include "Limelight.h"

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

+ (NSData*) pemFromSecCertificate:(SecCertificateRef)certRef {
    if (certRef == NULL) {
        return nil;
    }

    NSData* derData = (__bridge_transfer NSData*)SecCertificateCopyData(certRef);
    if (derData == nil || derData.length == 0) {
        return nil;
    }

    const unsigned char* p = (const unsigned char*)derData.bytes;
    X509* x509 = d2i_X509(NULL, &p, (long)derData.length);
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
