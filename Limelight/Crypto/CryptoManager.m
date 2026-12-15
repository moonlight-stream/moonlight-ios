//
//  CryptoManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "CryptoManager.h"

#include "Limelight.h"

#include <openssl/evp.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>
#include <openssl/pem.h>

@implementation CryptoManager
static NSData* key = nil;
static NSData* cert = nil;
static NSData* p12 = nil;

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

+ (NSData*) readCryptoObject:(NSString*)item {
#if TARGET_OS_TV
    return [[NSUserDefaults standardUserDefaults] dataForKey:item];
#else
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documentsDirectory = [paths objectAtIndex:0];
    NSString *file = [documentsDirectory stringByAppendingPathComponent:item];
    return [NSData dataWithContentsOfFile:file];
#endif
}

+ (void) writeCryptoObject:(NSString*)item data:(NSData*)data {
#if TARGET_OS_TV
    [[NSUserDefaults standardUserDefaults] setObject:data forKey:item];
#else
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documentsDirectory = [paths objectAtIndex:0];
    NSString *file = [documentsDirectory stringByAppendingPathComponent:item];
    [data writeToFile:file atomically:NO];
#endif
}

+ (NSData*) readCertFromFile {
    if (cert == nil) {
        cert = [CryptoManager readCryptoObject:@"client.crt"];
    }
    return cert;
}

+ (NSData*) readP12FromFile {
    if (p12 == nil) {
        p12 = [CryptoManager readCryptoObject:@"client.p12"];
    }
    return p12;
}

+ (NSData*) readKeyFromFile {
    if (key == nil) {
        key = [CryptoManager readCryptoObject:@"client.key"];
    }
    return key;
}

+ (bool) keyPairExists {
    bool keyFileExists = [CryptoManager readCryptoObject:@"client.key"] != nil;
    bool p12FileExists = [CryptoManager readCryptoObject:@"client.p12"] != nil;
    bool certFileExists = [CryptoManager readCryptoObject:@"client.crt"] != nil;
    
    return keyFileExists && p12FileExists && certFileExists;
}

+ (NSData*) createP12FromCertPem:(const char*)certPem keyPem:(const char*)keyPem useModernP12:(bool)useModernP12 {
    if (certPem == NULL || keyPem == NULL) {
        return nil;
    }

    BIO* certBio = BIO_new_mem_buf(certPem, -1);
    if (certBio == NULL) {
        return nil;
    }
    X509* x509 = PEM_read_bio_X509(certBio, NULL, NULL, NULL);
    BIO_free(certBio);
    if (x509 == NULL) {
        return nil;
    }

    BIO* keyBio = BIO_new_mem_buf(keyPem, -1);
    if (keyBio == NULL) {
        X509_free(x509);
        return nil;
    }
    EVP_PKEY* pkey = PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL);
    BIO_free(keyBio);
    if (pkey == NULL) {
        X509_free(x509);
        return nil;
    }

    const char* pass = "limelight";
    PKCS12* p12 = NULL;
    if (useModernP12) {
        p12 = PKCS12_create(pass,
                            "GameStream",
                            pkey,
                            x509,
                            NULL,
                            0,
                            0,
                            0,
                            0,
                            0);
    } else {
        p12 = PKCS12_create(pass,
                            "GameStream",
                            pkey,
                            x509,
                            NULL,
                            NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                            -1, // disable certificate encryption
                            2048,
                            -1, // disable the automatic MAC
                            0);
        // MAC it ourselves with SHA1 since older iOS/tvOS refuses to load anything else.
        if (p12 != NULL && PKCS12_set_mac(p12, pass, -1, NULL, 0, 1, EVP_sha1()) != 1) {
            PKCS12_free(p12);
            p12 = NULL;
        }
    }

    X509_free(x509);
    EVP_PKEY_free(pkey);

    if (p12 == NULL) {
        return nil;
    }

    BIO* p12Bio = BIO_new(BIO_s_mem());
    if (p12Bio == NULL) {
        PKCS12_free(p12);
        return nil;
    }

    int writeResult = i2d_PKCS12_bio(p12Bio, p12);
    PKCS12_free(p12);
    if (writeResult <= 0) {
        BIO_free(p12Bio);
        return nil;
    }

    BUF_MEM* mem = NULL;
    BIO_get_mem_ptr(p12Bio, &mem);
    if (mem == NULL || mem->length == 0) {
        BIO_free(p12Bio);
        return nil;
    }

    NSData* data = [NSData dataWithBytes:mem->data length:mem->length];
    BIO_free(p12Bio);
    return data;
}

+ (void) generateKeyPairUsingSSL {
    static dispatch_once_t pred;
    dispatch_once(&pred, ^{
        if (![CryptoManager keyPairExists]) {
            Log(LOG_I, @"Generating Certificate... ");
            PCLIENT_KEYPAIR keyPair = LiGenerateClientKeyPair(NULL);
            if (keyPair == NULL || keyPair->clientCertPem == NULL || keyPair->clientKeyPem == NULL) {
                Log(LOG_E, @"Failed to generate client keypair");
                LiFreeClientKeyPair(keyPair);
                return;
            }

            bool useModernP12 = false;
            if (@available(iOS 18.0, tvOS 18.0, *)) {
                useModernP12 = true;
            }

            NSData* certData = [NSData dataWithBytes:keyPair->clientCertPem length:strlen(keyPair->clientCertPem)];
            NSData* keyData = [NSData dataWithBytes:keyPair->clientKeyPem length:strlen(keyPair->clientKeyPem)];
            NSData* p12Data = [CryptoManager createP12FromCertPem:keyPair->clientCertPem
                                                           keyPem:keyPair->clientKeyPem
                                                     useModernP12:useModernP12];

            LiFreeClientKeyPair(keyPair);

            if (p12Data == nil) {
                Log(LOG_E, @"Failed to generate PKCS12 certificate");
                return;
            }

            [CryptoManager writeCryptoObject:@"client.crt" data:certData];
            [CryptoManager writeCryptoObject:@"client.p12" data:p12Data];
            [CryptoManager writeCryptoObject:@"client.key" data:keyData];

            Log(LOG_I, @"Certificate created");
        }
    });
}

@end
