//
//  HttpManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/16/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpResponse.h"
#import "HttpRequest.h"
#import "StreamConfiguration.h"
#import "TemporaryHost.h"

@interface HttpManager : NSObject <NSURLSessionTaskDelegate>

- (id) initWithHost:(TemporaryHost*) host;
- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short) httpsPort serverCert:(NSData*) serverCert;
- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short) httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL) useTrueUid;
- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short) httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL) useTrueUid
           preferHttps:(BOOL) preferHttps;
- (void) setUseTrueUid:(BOOL) useTrueUid;
- (void) setServerCert:(NSData*) serverCert;
- (NSData*) serverCert;
- (void) setPreferHttps:(BOOL) preferHttps;
- (void) setHttpsPort:(unsigned short) httpsPort;
- (unsigned short) httpsPort;
- (NSString*) hostAddress;
- (NSString*) expectedServerId;
- (NSString*) uniqueId;
- (NSURLRequest*) newAppListRequest;
- (NSURLRequest*) newServerInfoRequest:(bool)fastFail;
- (NSURLRequest*) newHttpServerInfoRequest:(bool)fastFail;
- (NSURLRequest*) newHttpServerInfoRequest;
- (NSURLRequest*) newLaunchOrResumeRequest:(NSString*)verb config:(StreamConfiguration*)config;
- (NSURLRequest*) newQuitAppRequest;
- (NSURLRequest*) newAppAssetRequestWithAppId:(NSString*)appId;
- (void) executeRequestSynchronously:(HttpRequest*)request;
- (NSData*) executeRawRequestWithPath:(NSString*)path
                                query:(NSString*)query
                             useHttps:(BOOL)useHttps
                             postBody:(NSData*)postBody
                          contentType:(NSString*)contentType
                            timeoutMs:(uint32_t)timeoutMs
                           pinnedCert:(NSData*)pinnedCert
                                error:(NSError**)error;
- (void) cancel;

@end

