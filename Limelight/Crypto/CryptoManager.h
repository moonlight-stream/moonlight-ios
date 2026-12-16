//
//  CryptoManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <Security/Security.h>

@interface CryptoManager : NSObject

+ (void) generateKeyPairUsingSSL;
+ (NSData*) readCertFromFile;
+ (NSData*) readKeyFromFile;
+ (SecIdentityRef) copyClientIdentity CF_RETURNS_RETAINED;
+ (NSData*) pemToDer:(NSData*)pemCertBytes;
+ (SecCertificateRef) createSecCertificateFromPem:(NSData*)pemCertBytes CF_RETURNS_RETAINED;
+ (SecKeyRef) createSecKeyFromPem:(NSData*)pemKeyBytes CF_RETURNS_RETAINED;

@end
