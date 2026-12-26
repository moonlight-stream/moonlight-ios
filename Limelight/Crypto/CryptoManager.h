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
+ (NSData*) derToPem:(NSData*)derCertBytes;
+ (BOOL) verifyCertChainPem:(NSString*)certChainPem forHostname:(NSString*)hostname;
+ (NSString*) fetchVerifiedServerIdentityForAddress:(NSString*)addressPortString
                                          httpsPort:(unsigned short)httpsPort
                                          timeoutMs:(uint32_t)timeoutMs
                                             status:(int*)outStatus;
+ (NSString*) computeSelfSignedServerIdFromDerCert:(NSData*)derCertBytes;
+ (BOOL) derCert:(NSData*)peerCertDer matchesPinnedSelfSignedDerCert:(NSData*)expectedCertDer;
+ (BOOL) legacyPairedDerCert:(NSData*)derCertBytes
             matchesIdentity:(NSString*)verifiedServerId
                  forAddress:(NSString*)addressPortString
                   httpsPort:(unsigned short)httpsPort;
+ (SecCertificateRef) createSecCertificateFromPem:(NSData*)pemCertBytes CF_RETURNS_RETAINED;
+ (SecKeyRef) createSecKeyFromPem:(NSData*)pemKeyBytes CF_RETURNS_RETAINED;

@end
