//
//  HttpManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/16/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpManager.h"
#import "HttpRequest.h"
#import "CryptoManager.h"
#import "IdManager.h"
#import "TemporaryApp.h"
#import "ServerInfoResponse.h"

#include <libxml2/libxml/xmlreader.h>
#include <string.h>

#include <Limelight.h>

#define SHORT_TIMEOUT_SEC 2
#define NORMAL_TIMEOUT_SEC 5
#define LONG_TIMEOUT_SEC 60

@implementation HttpManager {
    NSString* _urlSafeHostName;
    NSString* _baseHTTPURL;
    NSString* _uniqueId;
    NSData* _serverCert;
    NSData* _requestPinnedCert;
    BOOL _requestCertMismatch;
    
    TemporaryHost *_host; // May be nil
    NSString* _baseHTTPSURL;
}

+ (NSData*) fixXmlVersion:(NSData*) xmlData {
    NSString* dataString = [[NSString alloc] initWithData:xmlData encoding:NSUTF8StringEncoding];
    NSString* xmlString = [dataString stringByReplacingOccurrencesOfString:@"UTF-16" withString:@"UTF-8" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [dataString length])];
    
    return [xmlString dataUsingEncoding:NSUTF8StringEncoding];
}

- (void) setUseTrueUid:(BOOL) useTrueUid {
    _uniqueId = useTrueUid ? [IdManager getUniqueId] : @"0123456789ABCDEF";
}

- (NSString*) uniqueId {
    return _uniqueId;
}

- (id) initWithHost:(TemporaryHost*) host {
    self = [self initWithAddress:host.activeAddress
                      httpsPort:host.httpsPort
                     serverCert:host.serverCert
                     useTrueUid:!host.isNvidiaServerSoftware];
    _host = host;
    return self;
}

- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short)httpsPort serverCert:(NSData*) serverCert {
    return [self initWithAddress:hostAddressPortString
                      httpsPort:httpsPort
                     serverCert:serverCert
                     useTrueUid:NO];
}

- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short)httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL)useTrueUid {
    self = [super init];
    [self setUseTrueUid:useTrueUid];
    _serverCert = serverCert;
    
    NSString* address = [Utils addressPortStringToAddress:hostAddressPortString];
    unsigned short port = [Utils addressPortStringToPort:hostAddressPortString];
    
    // If this is an IPv6 literal, we must properly enclose it in brackets
    if ([address containsString:@":"]) {
        _urlSafeHostName = [NSString stringWithFormat:@"[%@]", address];
    } else {
        _urlSafeHostName = address;
    }
    
    _baseHTTPURL = [NSString stringWithFormat:@"http://%@:%u", _urlSafeHostName, port];
    
    if (httpsPort) {
        _baseHTTPSURL = [NSString stringWithFormat:@"https://%@:%u", _urlSafeHostName, httpsPort];
    }
    
    return self;
}

- (BOOL) ensureHttpsUrlPopulated:(bool)fastFail {
    if (!_baseHTTPSURL) {
        // Use the caller's provided port if one was specified
        if (_host && _host.httpsPort != 0) {
            _baseHTTPSURL = [NSString stringWithFormat:@"https://%@:%u", _urlSafeHostName, _host.httpsPort];
        }
        else {
            // Query the host to retrieve the HTTPS port
            ServerInfoResponse* serverInfoResponse = [[ServerInfoResponse alloc] init];
            [self executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResponse withUrlRequest:[self newHttpServerInfoRequest:false]]];
            TemporaryHost* dummyHost = [[TemporaryHost alloc] init];
            if (![serverInfoResponse isStatusOk]) {
                return NO;
            }
            [serverInfoResponse populateHost:dummyHost];
            
            // Pass the port back if the caller provided storage for it
            if (_host) {
                _host.httpsPort = dummyHost.httpsPort;
            }
            
            _baseHTTPSURL = [NSString stringWithFormat:@"https://%@:%u", _urlSafeHostName, dummyHost.httpsPort];
        }
    }
    
    return YES;
}

- (void) executeRequestSynchronously:(HttpRequest*)request {
    // This is a special case to handle failure of HTTPS port fetching
    if (!request.request) {
        if (request.response) {
            request.response.statusCode = EHOSTDOWN;
            request.response.statusMessage = @"Host is unreachable";
        }
        
        return;
    }

    __block NSData* requestResp = nil;
    __block NSError* respError = nil;
    __block dispatch_semaphore_t requestLock = dispatch_semaphore_create(0);
    
    Log(LOG_D, @"Making Request: %@", request);
    NSURLSession* urlSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:self delegateQueue:nil];
    [[urlSession dataTaskWithRequest:request.request completionHandler:^(NSData * __nullable data, NSURLResponse * __nullable response, NSError * __nullable error) {
        
        if (error != NULL) {
            Log(LOG_D, @"Connection error: %@", error);
            respError = error;
        }
        else {
            Log(LOG_D, @"Received response: %@", response);

            if (data != NULL) {
                Log(LOG_D, @"\n\nReceived data: %@\n\n", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
                if ([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] != nil) {
                    requestResp = [HttpManager fixXmlVersion:data];
                } else {
                    requestResp = data;
                }
            }
        }
        
        dispatch_semaphore_signal(requestLock);
    }] resume];
    
    dispatch_semaphore_wait(requestLock, DISPATCH_TIME_FOREVER);
    [urlSession invalidateAndCancel];
    
    if (!respError && request.response) {
        [request.response populateWithData:requestResp];
        
        // If the fallback error code was detected, issue the fallback request
        if (request.response.statusCode == request.fallbackError && request.fallbackRequest != NULL) {
            Log(LOG_D, @"Request failed with fallback error code: %d", request.fallbackError);
            request.request = request.fallbackRequest;
            request.fallbackError = 0;
            request.fallbackRequest = NULL;
            [self executeRequestSynchronously:request];
        }
    }
    else if (respError && [respError code] == NSURLErrorServerCertificateUntrusted) {
        // We must have a pinned cert for HTTPS. If we fail, it must be due to
        // a non-matching cert, not because we had no cert at all.
        assert(_serverCert != nil);
        
        if (request.fallbackRequest) {
            // This will fall back to HTTP on serverinfo queries to allow us to pair again
            // and get the server cert updated.
            Log(LOG_D, @"Attempting fallback request after certificate trust failure");
            request.request = request.fallbackRequest;
            request.fallbackError = 0;
            request.fallbackRequest = NULL;
            [self executeRequestSynchronously:request];
        }
    }
    else if (respError && request.response) {
        request.response.statusCode = [respError code];
        request.response.statusMessage = [respError localizedDescription];
    }
}

- (NSData*) executeRawRequestWithPath:(NSString*)path
                                query:(NSString*)query
                             useHttps:(BOOL)useHttps
                             postBody:(NSData*)postBody
                          contentType:(NSString*)contentType
                            timeoutMs:(uint32_t)timeoutMs
                           pinnedCert:(NSData*)pinnedCert
                                error:(NSError**)error {
    if (useHttps) {
        if (![self ensureHttpsUrlPopulated:NO]) {
            if (error != NULL) {
                *error = [NSError errorWithDomain:NSURLErrorDomain
                                             code:NSURLErrorCannotConnectToHost
                                         userInfo:@{NSLocalizedDescriptionKey: @"Host is unreachable"}];
            }
            return nil;
        }
        if (pinnedCert == nil && _serverCert == nil) {
            if (error != NULL) {
                *error = [NSError errorWithDomain:NSURLErrorDomain
                                             code:NSURLErrorServerCertificateUntrusted
                                         userInfo:@{NSLocalizedDescriptionKey: @"Server certificate missing"}];
            }
            return nil;
        }
    }

    NSString* baseUrl = useHttps ? _baseHTTPSURL : _baseHTTPURL;
    NSString* requestPath = path != nil ? path : @"";
    NSString* urlString;
    if (query != nil && [query length] > 0) {
        urlString = [NSString stringWithFormat:@"%@%@?%@", baseUrl, requestPath, query];
    } else {
        urlString = [NSString stringWithFormat:@"%@%@", baseUrl, requestPath];
    }

    NSURL* url = [NSURL URLWithString:urlString];
    if (url == nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:NSURLErrorDomain
                                         code:NSURLErrorBadURL
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid request URL"}];
        }
        return nil;
    }

    NSURLSessionConfiguration* sessionConfig = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSTimeInterval timeoutInterval = (timeoutMs == 0) ? sessionConfig.timeoutIntervalForResource : ((NSTimeInterval)timeoutMs / 1000.0);
    sessionConfig.timeoutIntervalForRequest = timeoutInterval;
    if (timeoutInterval > sessionConfig.timeoutIntervalForResource) {
        sessionConfig.timeoutIntervalForResource = timeoutInterval;
    }

    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
    [request setTimeoutInterval:timeoutInterval];
    if (postBody != nil) {
        request.HTTPMethod = @"POST";
        request.HTTPBody = postBody;
        if (contentType != nil && [contentType length] > 0) {
            [request setValue:contentType forHTTPHeaderField:@"Content-Type"];
        }
    } else {
        request.HTTPMethod = @"GET";
    }

    __block NSData* requestResp = nil;
    __block NSError* respError = nil;
    __block dispatch_semaphore_t requestLock = dispatch_semaphore_create(0);

    _requestPinnedCert = useHttps ? pinnedCert : nil;
    _requestCertMismatch = NO;

    Log(LOG_D, @"Making raw request: %@", url);
    NSURLSession* urlSession = [NSURLSession sessionWithConfiguration:sessionConfig delegate:self delegateQueue:nil];
    [[urlSession dataTaskWithRequest:request completionHandler:^(NSData * __nullable data, NSURLResponse * __nullable response, NSError * __nullable taskError) {
        if (taskError != NULL) {
            Log(LOG_D, @"Connection error: %@", taskError);
            respError = taskError;
        }
        else {
            Log(LOG_D, @"Received response: %@", response);
            requestResp = data;
        }

        dispatch_semaphore_signal(requestLock);
    }] resume];

    dispatch_semaphore_wait(requestLock, DISPATCH_TIME_FOREVER);
    [urlSession invalidateAndCancel];

    BOOL certMismatch = _requestCertMismatch;
    _requestPinnedCert = nil;
    _requestCertMismatch = NO;

    if (respError != nil) {
        if (certMismatch) {
            respError = [NSError errorWithDomain:NSURLErrorDomain
                                            code:NSURLErrorServerCertificateUntrusted
                                        userInfo:@{NSLocalizedDescriptionKey: @"Server certificate mismatch"}];
        }
        if (error != NULL) {
            *error = respError;
        }
        return nil;
    }

    return requestResp != nil ? requestResp : [NSData data];
}

- (NSURLRequest*) createRequestFromString:(NSString*) urlString timeout:(int)timeout {
    NSURL* url = [[NSURL alloc] initWithString:urlString];
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
    [request setTimeoutInterval:timeout];
    return request;
}

- (NSURLRequest *)newAppListRequest {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/applist?uniqueid=%@", _baseHTTPSURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest *)newServerInfoRequest:(bool)fastFail {
    if (_serverCert == nil) {
        // Use HTTP if the cert is not pinned yet
        return [self newHttpServerInfoRequest:fastFail];
    }
    
    if (![self ensureHttpsUrlPopulated:fastFail]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/serverinfo?uniqueid=%@", _baseHTTPSURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:(fastFail ? SHORT_TIMEOUT_SEC : NORMAL_TIMEOUT_SEC)];
}

- (NSURLRequest *)newHttpServerInfoRequest:(bool)fastFail {
    NSString* urlString = [NSString stringWithFormat:@"%@/serverinfo", _baseHTTPURL];
    return [self createRequestFromString:urlString timeout:(fastFail ? SHORT_TIMEOUT_SEC : NORMAL_TIMEOUT_SEC)];
}

- (NSURLRequest *)newHttpServerInfoRequest {
    return [self newHttpServerInfoRequest:false];
}

- (NSURLRequest*) newLaunchOrResumeRequest:(NSString*)verb config:(StreamConfiguration*)config {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    // Using an FPS value over 60 causes SOPS to default to 720p60,
    // so force it to 0 to ensure the correct resolution is set. We
    // used to use 60 here but that locked the frame rate to 60 FPS
    // on GFE 3.20.3. We do not do this hack for Sunshine (which is
    // indicated by a negative version in the last field.
    int fps = (config.frameRate > 60 && ![config.appVersion containsString:@".-"]) ? 0 : config.frameRate;
    
    NSString* urlString = [NSString stringWithFormat:@"%@/%@?uniqueid=%@&appid=%@&mode=%dx%dx%d&additionalStates=1&sops=%d&rikey=%@&rikeyid=%d%@&localAudioPlayMode=%d&surroundAudioInfo=%d&remoteControllersBitmap=%d&gcmap=%d&gcpersist=%d%s",
                           _baseHTTPSURL, verb, _uniqueId,
                           config.appID,
                           config.width, config.height, fps,
                           config.optimizeGameSettings ? 1 : 0,
                           [Utils bytesToHex:config.riKey], config.riKeyId,
                           (config.supportedVideoFormats & VIDEO_FORMAT_MASK_10BIT) ? @"&hdrMode=1&clientHdrCapVersion=0&clientHdrCapSupportedFlagsInUint32=0&clientHdrCapMetaDataId=NV_STATIC_METADATA_TYPE_1&clientHdrCapDisplayData=0x0x0x0x0x0x0x0x0x0x0": @"",
                           config.playAudioOnPC ? 1 : 0,
                           SURROUNDAUDIOINFO_FROM_AUDIO_CONFIGURATION(config.audioConfiguration),
                           config.gamepadMask, config.gamepadMask,
                           !config.multiController ? 1 : 0,
                           LiGetLaunchUrlQueryParameters()];
    Log(LOG_I, @"Requesting: %@", urlString);
    // This blocks while the app is launching
    return [self createRequestFromString:urlString timeout:LONG_TIMEOUT_SEC];
}

- (NSURLRequest*) newQuitAppRequest {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/cancel?uniqueid=%@", _baseHTTPSURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:LONG_TIMEOUT_SEC];
}

- (NSURLRequest*) newAppAssetRequestWithAppId:(NSString *)appId {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/appasset?uniqueid=%@&appid=%@&AssetType=2&AssetIdx=0", _baseHTTPSURL, _uniqueId, appId];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

// Returns an array containing the certificate
- (NSArray*)getCertificate:(SecIdentityRef) identity {
    SecCertificateRef certificate = nil;
    
    SecIdentityCopyCertificate(identity, &certificate);
    
    return [[NSArray alloc] initWithObjects:(__bridge_transfer id)certificate, nil];
}

// Returns the identity
- (SecIdentityRef)getClientCertificate {
    SecIdentityRef identityApp = nil;
    CFDataRef p12Data = (__bridge CFDataRef)[CryptoManager readP12FromFile];

    CFStringRef password = CFSTR("limelight");
    const void *keys[] = { kSecImportExportPassphrase };
    const void *values[] = { password };
    CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 1, NULL, NULL);
    CFArrayRef items = nil;
    OSStatus securityError = SecPKCS12Import(p12Data, options, &items);

    if (securityError == errSecSuccess) {
        //Log(LOG_D, @"Success opening p12 certificate. Items: %ld", CFArrayGetCount(items));
        CFDictionaryRef identityDict = CFArrayGetValueAtIndex(items, 0);
        identityApp = (SecIdentityRef)CFRetain(CFDictionaryGetValue(identityDict, kSecImportItemIdentity));
        CFRelease(items);
    } else {
        Log(LOG_E, @"Error opening Certificate.");
    }
    
    CFRelease(options);
    CFRelease(password);
    
    return identityApp;
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(nonnull void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential * __nullable))completionHandler {
    // Allow untrusted server certificates
    if([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust])
    {
        NSURLSessionAuthChallengeDisposition rejectDisposition = (_requestPinnedCert != nil)
            ? NSURLSessionAuthChallengeCancelAuthenticationChallenge
            : NSURLSessionAuthChallengePerformDefaultHandling;

        CFArrayRef certChain = SecTrustCopyCertificateChain(challenge.protectionSpace.serverTrust);
        if (certChain == NULL || CFArrayGetCount(certChain) != 1) {
            Log(LOG_E, @"Server certificate count mismatch");
            if (certChain != NULL) {
                CFRelease(certChain);
            }
            if (_requestPinnedCert != nil) {
                _requestCertMismatch = YES;
            }
            completionHandler(rejectDisposition, NULL);
            return;
        }
        
        SecCertificateRef actualCert = (SecCertificateRef)CFArrayGetValueAtIndex(certChain, 0);
        if (actualCert == NULL) {
            Log(LOG_E, @"Server certificate parsing error");
            CFRelease(certChain);
            if (_requestPinnedCert != nil) {
                _requestCertMismatch = YES;
            }
            completionHandler(rejectDisposition, NULL);
            return;
        }
        
        CFDataRef actualCertData = SecCertificateCopyData(actualCert);
        CFRelease(certChain);
        if (actualCertData == nil) {
            Log(LOG_E, @"Server certificate data parsing error");
            if (_requestPinnedCert != nil) {
                _requestCertMismatch = YES;
            }
            completionHandler(rejectDisposition, NULL);
            return;
        }
        
        NSData* expectedCert = _requestPinnedCert != nil ? _requestPinnedCert : _serverCert;
        if (expectedCert == nil || !CFEqual(actualCertData, (__bridge CFDataRef)expectedCert)) {
            Log(LOG_E, @"Server certificate mismatch");
            CFRelease(actualCertData);
            if (_requestPinnedCert != nil) {
                _requestCertMismatch = YES;
            }
            completionHandler(rejectDisposition, NULL);
            return;
        }
        
        CFRelease(actualCertData);
        
        // Allow TLS handshake to proceed
        completionHandler(NSURLSessionAuthChallengeUseCredential,
                          [NSURLCredential credentialForTrust: challenge.protectionSpace.serverTrust]);
    }
    // Respond to client certificate challenge with our certificate
    else if ([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodClientCertificate])
    {
        SecIdentityRef identity = [self getClientCertificate];
        NSArray* certArray = [self getCertificate:identity];
        NSURLCredential* newCredential = [NSURLCredential credentialWithIdentity:identity certificates:certArray persistence:NSURLCredentialPersistencePermanent];
        CFRelease(identity);
        completionHandler(NSURLSessionAuthChallengeUseCredential, newCredential);
    }
    else
    {
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
    }
}

@end
