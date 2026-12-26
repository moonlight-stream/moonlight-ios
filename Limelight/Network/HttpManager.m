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

#define MAX_DEFAULT_RESPONSE_SIZE (256 * 1024)
#define MAX_APPLIST_RESPONSE_SIZE (4 * 1024 * 1024)
#define MAX_APPASSET_RESPONSE_SIZE (16 * 1024 * 1024)

@implementation HttpManager {
    NSString* _hostAddress;
    NSString* _urlSafeHostName;
    unsigned short _httpPort;
    NSString* _uniqueId;
    NSData* _serverCert;
    NSData* _renewedServerCert;
    BOOL _preferHttps;
    unsigned short _httpsPort;
    BOOL _isRawRequest;
    NSData* _requestPinnedCert;
    BOOL _requestCertMismatch;
    NSUInteger _requestMaxResponseSize;
    NSMutableData* _requestData;
    NSError* _requestError;
    dispatch_semaphore_t _requestLock;
    
    TemporaryHost *_host; // May be nil
    NSURLSession* _activeSession;
    BOOL _cancelled;
}

+ (NSData*) fixXmlVersion:(NSData*) xmlData {
    NSString* dataString = [[NSString alloc] initWithData:xmlData encoding:NSUTF8StringEncoding];
    NSString* xmlString = [dataString stringByReplacingOccurrencesOfString:@"UTF-16" withString:@"UTF-8" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [dataString length])];
    
    return [xmlString dataUsingEncoding:NSUTF8StringEncoding];
}

- (void) setUseTrueUid:(BOOL) useTrueUid {
    _uniqueId = useTrueUid ? [IdManager getUniqueId] : @"0123456789ABCDEF";
}

- (void) setServerCert:(NSData*) serverCert {
    _serverCert = serverCert;
}

- (NSData*) serverCert {
    return _serverCert;
}

- (void) setPreferHttps:(BOOL) preferHttps {
    _preferHttps = preferHttps;
}

- (void) setHttpsPort:(unsigned short) httpsPort {
    _httpsPort = httpsPort;
}

- (unsigned short) httpsPort {
    return _httpsPort != 0 ? _httpsPort : (_host != nil ? _host.httpsPort : 0);
}

- (NSString*) hostAddress {
    return _hostAddress;
}

- (NSString*) expectedServerId {
    return _host != nil ? _host.serverId : nil;
}

- (NSString*) uniqueId {
    return _uniqueId;
}

- (id) initWithHost:(TemporaryHost*) host {
    BOOL isCaTrusted = NO;
    NSString* activeAddress = nil;
    unsigned short httpsPort = 0;
    NSData* serverCert = nil;
    BOOL isNvidiaServerSoftware = YES;
    @synchronized (host) {
        isCaTrusted = [host isCaTrustedIdentity];
        activeAddress = host.activeAddress;
        httpsPort = host.httpsPort;
        serverCert = isCaTrusted ? nil : host.serverCert;
        isNvidiaServerSoftware = host.isNvidiaServerSoftware;
    }
    self = [self initWithAddress:activeAddress
                      httpsPort:httpsPort
                     serverCert:serverCert
                     useTrueUid:!isNvidiaServerSoftware
                    preferHttps:isCaTrusted];
    _host = host;
    return self;
}

- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short)httpsPort serverCert:(NSData*) serverCert {
    return [self initWithAddress:hostAddressPortString
                      httpsPort:httpsPort
                     serverCert:serverCert
                     useTrueUid:NO
                    preferHttps:NO];
}

- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short)httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL)useTrueUid {
    return [self initWithAddress:hostAddressPortString
                      httpsPort:httpsPort
                     serverCert:serverCert
                     useTrueUid:useTrueUid
                    preferHttps:NO];
}

- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short)httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL)useTrueUid
           preferHttps:(BOOL)preferHttps {
    self = [super init];
    [self setUseTrueUid:useTrueUid];
    _serverCert = serverCert;
    _preferHttps = preferHttps;
    _httpsPort = httpsPort;
    
    NSString* address = [Utils addressPortStringToAddress:hostAddressPortString];
    _httpPort = [Utils addressPortStringToPort:hostAddressPortString];
    _hostAddress = address;
    
    // If this is an IPv6 literal, we must properly enclose it in brackets
    if ([address containsString:@":"]) {
        _urlSafeHostName = [NSString stringWithFormat:@"[%@]", address];
    } else {
        _urlSafeHostName = address;
    }
    
    return self;
}

- (NSURLComponents*) baseComponentsUsingHttps:(BOOL)useHttps {
    if (_urlSafeHostName.length == 0) {
        return nil;
    }
    unsigned short port = useHttps ? _httpsPort : _httpPort;
    if (port == 0) {
        return nil;
    }

    NSURLComponents* components = [[NSURLComponents alloc] init];
    components.scheme = useHttps ? @"https" : @"http";
    components.host = _urlSafeHostName;
    components.port = @(port);
    return components;
}

- (BOOL) ensureHttpsUrlPopulated:(bool)fastFail {
    if (_urlSafeHostName.length == 0) {
        return NO;
    }
    if (_httpsPort == 0) {
        if (_host && _host.httpsPort != 0) {
            _httpsPort = _host.httpsPort;
        }
        else {
            // Query the host to retrieve the HTTPS port
            ServerInfoResponse* serverInfoResponse = [[ServerInfoResponse alloc] init];
            [self executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResponse withUrlRequest:[self newHttpServerInfoRequest:fastFail]]];
            TemporaryHost* dummyHost = [[TemporaryHost alloc] init];
            if (![serverInfoResponse isStatusOk]) {
                return NO;
            }
            [serverInfoResponse populateHost:dummyHost];
            
            _httpsPort = dummyHost.httpsPort;
            
            // Pass the port back if the caller provided storage for it
            if (_host) {
                _host.httpsPort = dummyHost.httpsPort;
            }
        }
    }
    
    return _httpsPort != 0;
}

- (void) cancel {
    NSURLSession* sessionToCancel = nil;
    @synchronized (self) {
        _cancelled = YES;
        sessionToCancel = _activeSession;
    }
    [sessionToCancel invalidateAndCancel];
}

- (BOOL) isCancelled {
    @synchronized (self) {
        return _cancelled;
    }
}

+ (NSError*) cancelledError {
    return [NSError errorWithDomain:NSURLErrorDomain
                               code:NSURLErrorCancelled
                           userInfo:@{NSLocalizedDescriptionKey: @"Request cancelled"}];
}

+ (NSURLSessionConfiguration*) createSessionConfiguration {
    NSURLSessionConfiguration* sessionConfig = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    sessionConfig.HTTPShouldSetCookies = NO;
    sessionConfig.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
    sessionConfig.HTTPCookieStorage = nil;
    sessionConfig.URLCache = nil;
    sessionConfig.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    sessionConfig.URLCredentialStorage = nil;
    return sessionConfig;
}

+ (NSUInteger) maxResponseSizeForRequest:(NSURLRequest*)urlRequest {
    NSString* path = urlRequest.URL.path;
    if ([path isEqualToString:@"/applist"]) {
        return MAX_APPLIST_RESPONSE_SIZE;
    } else if ([path isEqualToString:@"/appasset"]) {
        return MAX_APPASSET_RESPONSE_SIZE;
    }
    return MAX_DEFAULT_RESPONSE_SIZE;
}

- (NSData*) executeUrlRequest:(NSURLRequest*)urlRequest
                sessionConfig:(NSURLSessionConfiguration*)sessionConfig
                 isRawRequest:(BOOL)isRawRequest
                   pinnedCert:(NSData*)pinnedCert
                  renewedCert:(NSData**)outRenewedCert
                        error:(NSError**)outError {
    if (outRenewedCert != NULL) {
        *outRenewedCert = nil;
    }

    if ([self isCancelled]) {
        if (outError != NULL) {
            *outError = [HttpManager cancelledError];
        }
        return nil;
    }

    _isRawRequest = isRawRequest;
    _requestPinnedCert = pinnedCert;
    _renewedServerCert = nil;
    _requestCertMismatch = NO;
    _requestMaxResponseSize = [HttpManager maxResponseSizeForRequest:urlRequest];
    _requestData = nil;
    _requestError = nil;
    _requestLock = dispatch_semaphore_create(0);

    NSURLSession* urlSession = [NSURLSession sessionWithConfiguration:sessionConfig delegate:self delegateQueue:nil];
    NSURLSessionDataTask* task = [urlSession dataTaskWithRequest:urlRequest];

    BOOL cancelled = NO;
    @synchronized (self) {
        if (_cancelled) {
            cancelled = YES;
        } else {
            _activeSession = urlSession;
            [task resume];
        }
    }
    if (cancelled) {
        [urlSession invalidateAndCancel];
        _isRawRequest = NO;
        _requestPinnedCert = nil;
        _renewedServerCert = nil;
        _requestCertMismatch = NO;
        _requestMaxResponseSize = 0;
        _requestData = nil;
        _requestError = nil;
        _requestLock = nil;
        if (outError != NULL) {
            *outError = [HttpManager cancelledError];
        }
        return nil;
    }

    dispatch_semaphore_wait(_requestLock, DISPATCH_TIME_FOREVER);
    @synchronized (self) {
        if (_activeSession == urlSession) {
            _activeSession = nil;
        }
    }
    [urlSession invalidateAndCancel];

    NSData* requestResp = _requestData;
    NSError* respError = _requestError;
    BOOL certMismatch = _requestCertMismatch;
    NSData* renewedCert = _renewedServerCert;
    _isRawRequest = NO;
    _requestPinnedCert = nil;
    _renewedServerCert = nil;
    _requestCertMismatch = NO;
    _requestMaxResponseSize = 0;
    _requestData = nil;
    _requestError = nil;
    _requestLock = nil;

    if (respError != nil) {
        if (certMismatch) {
            respError = [NSError errorWithDomain:NSURLErrorDomain
                                            code:NSURLErrorServerCertificateUntrusted
                                        userInfo:@{NSLocalizedDescriptionKey: @"Server certificate mismatch"}];
        }
        if (outError != NULL) {
            *outError = respError;
        }
        return nil;
    }

    if (outRenewedCert != NULL) {
        *outRenewedCert = renewedCert;
    }

    return requestResp != nil ? requestResp : [NSData data];
}

- (void) executeRequestSynchronously:(HttpRequest*)request {
    if ([self isCancelled]) {
        if (request.response) {
            NSError* cancelError = [HttpManager cancelledError];
            request.response.statusCode = cancelError.code;
            request.response.statusMessage = cancelError.localizedDescription;
        }
        return;
    }

    // This is a special case to handle failure of HTTPS port fetching
    if (!request.request) {
        if (request.response) {
            request.response.statusCode = EHOSTDOWN;
            request.response.statusMessage = @"Host is unreachable";
        }
        
        return;
    }

    Log(LOG_D, @"Making Request: %@", request);
    NSURLSessionConfiguration* sessionConfig = [HttpManager createSessionConfiguration];
    NSTimeInterval timeoutInterval = request.request.timeoutInterval > 0 ? request.request.timeoutInterval : LONG_TIMEOUT_SEC;
    sessionConfig.timeoutIntervalForRequest = timeoutInterval;
    sessionConfig.timeoutIntervalForResource = timeoutInterval;

    NSData* renewedCert = nil;
    NSError* respError = nil;
    NSData* requestResp = [self executeUrlRequest:request.request
                                    sessionConfig:sessionConfig
                                     isRawRequest:NO
                                       pinnedCert:nil
                                      renewedCert:&renewedCert
                                            error:&respError];
    
    if (requestResp != nil && renewedCert != nil && _serverCert != nil) {
        Log(LOG_I, @"Updating pinned server certificate after same-key renewal for %@", _hostAddress);
        _serverCert = renewedCert;
        if (_host != nil) {
            @synchronized (_host) {
                if (![_host isCaTrustedIdentity]) {
                    _host.serverCert = renewedCert;
                }
            }
        }
    }
    
    if (requestResp != nil && request.response) {
        if (requestResp.length > 0) {
            NSString* dataString = [[NSString alloc] initWithData:requestResp encoding:NSUTF8StringEncoding];
            Log(LOG_D, @"\n\nReceived data: %@\n\n", dataString);
            if (dataString != nil) {
                requestResp = [HttpManager fixXmlVersion:requestResp];
            }
        }
        [request.response populateWithData:requestResp];
    }
    else if (respError && request.response) {
        request.response.statusCode = [respError code];
        request.response.statusMessage = [respError localizedDescription];
    }
    
    // If the fallback error code was detected, issue the fallback request
    if (request.response && request.response.statusCode == request.fallbackError && request.fallbackRequest != NULL) {
        Log(LOG_D, @"Request failed with fallback error code: %d", request.fallbackError);
        request.request = request.fallbackRequest;
        request.fallbackError = 0;
        request.fallbackRequest = NULL;
        [self executeRequestSynchronously:request];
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
    if ([self isCancelled]) {
        if (error != NULL) {
            *error = [HttpManager cancelledError];
        }
        return nil;
    }

    if (useHttps) {
        if (![self ensureHttpsUrlPopulated:NO]) {
            if (error != NULL) {
                if ([self isCancelled]) {
                    *error = [HttpManager cancelledError];
                } else {
                    *error = [NSError errorWithDomain:NSURLErrorDomain
                                                 code:NSURLErrorCannotConnectToHost
                                             userInfo:@{NSLocalizedDescriptionKey: @"Host is unreachable"}];
                }
            }
            return nil;
        }
    }

    NSURLComponents* components = [self baseComponentsUsingHttps:useHttps];
    if (components != nil) {
        components.path = path != nil ? path : @"";
        if (query != nil && [query length] > 0) {
            @try {
                components.percentEncodedQuery = query;
            } @catch (NSException* exception) {
                Log(LOG_W, @"Invalid raw request query: %@", exception.reason);
                components = nil;
            }
        }
    }

    NSURL* url = components.URL;
    if (url == nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:NSURLErrorDomain
                                         code:NSURLErrorBadURL
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid request URL"}];
        }
        return nil;
    }

    NSURLSessionConfiguration* sessionConfig = [HttpManager createSessionConfiguration];
    NSTimeInterval timeoutInterval = (timeoutMs == 0) ? sessionConfig.timeoutIntervalForResource : ((NSTimeInterval)timeoutMs / 1000.0);
    sessionConfig.timeoutIntervalForRequest = timeoutInterval;
    if (timeoutMs > 0) {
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

    Log(LOG_D, @"Making raw request: %@", url);
    return [self executeUrlRequest:request
                     sessionConfig:sessionConfig
                      isRawRequest:YES
                        pinnedCert:(useHttps ? pinnedCert : nil)
                       renewedCert:NULL
                             error:error];
}

- (NSURLRequest*) createRequestWithComponents:(NSURLComponents*)components timeout:(int)timeout {
    NSURL* url = components.URL;
    if (url == nil) {
        return nil;
    }
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
    [request setTimeoutInterval:timeout];
    return request;
}

- (NSURLRequest *)newAppListRequest {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSURLComponents* components = [self baseComponentsUsingHttps:YES];
    components.path = @"/applist";
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"uniqueid" value:_uniqueId],
    ];
    return [self createRequestWithComponents:components timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest *)newServerInfoRequest:(bool)fastFail {
    if (!_preferHttps && _serverCert == nil) {
        // Use HTTP if the cert is not pinned yet and host is not CA-trusted
        return [self newHttpServerInfoRequest:fastFail];
    }
    
    if (![self ensureHttpsUrlPopulated:fastFail]) {
        return nil;
    }
    
    NSURLComponents* components = [self baseComponentsUsingHttps:YES];
    components.path = @"/serverinfo";
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"uniqueid" value:_uniqueId],
    ];
    return [self createRequestWithComponents:components timeout:(fastFail ? SHORT_TIMEOUT_SEC : NORMAL_TIMEOUT_SEC)];
}

- (NSURLRequest *)newHttpServerInfoRequest:(bool)fastFail {
    NSURLComponents* components = [self baseComponentsUsingHttps:NO];
    components.path = @"/serverinfo";
    return [self createRequestWithComponents:components timeout:(fastFail ? SHORT_TIMEOUT_SEC : NORMAL_TIMEOUT_SEC)];
}

- (NSURLRequest *)newHttpServerInfoRequest {
    return [self newHttpServerInfoRequest:false];
}

- (NSURLRequest*) newLaunchOrResumeRequest:(NSString*)verb config:(StreamConfiguration*)config {
    if (![self ensureHttpsUrlPopulated:NO] || verb.length == 0 || config.appID == nil) {
        return nil;
    }
    
    // Using an FPS value over 60 causes SOPS to default to 720p60,
    // so force it to 0 to ensure the correct resolution is set. We
    // used to use 60 here but that locked the frame rate to 60 FPS
    // on GFE 3.20.3. We do not do this hack for Sunshine (which is
    // indicated by a negative version in the last field.
    int fps = (config.frameRate > 60 && ![config.appVersion containsString:@".-"]) ? 0 : config.frameRate;
    
    NSString* riKeyHex = [Utils bytesToHex:config.riKey];
    NSMutableArray<NSURLQueryItem*>* queryItems = [NSMutableArray arrayWithArray:@[
        [NSURLQueryItem queryItemWithName:@"uniqueid" value:_uniqueId],
        [NSURLQueryItem queryItemWithName:@"appid" value:config.appID],
        [NSURLQueryItem queryItemWithName:@"mode" value:[NSString stringWithFormat:@"%dx%dx%d", config.width, config.height, fps]],
        [NSURLQueryItem queryItemWithName:@"additionalStates" value:@"1"],
        [NSURLQueryItem queryItemWithName:@"sops" value:(config.optimizeGameSettings ? @"1" : @"0")],
        [NSURLQueryItem queryItemWithName:@"rikey" value:riKeyHex],
        [NSURLQueryItem queryItemWithName:@"rikeyid" value:[NSString stringWithFormat:@"%d", config.riKeyId]],
    ]];
    if (config.supportedVideoFormats & VIDEO_FORMAT_MASK_10BIT) {
        [queryItems addObjectsFromArray:@[
            [NSURLQueryItem queryItemWithName:@"hdrMode" value:@"1"],
            [NSURLQueryItem queryItemWithName:@"clientHdrCapVersion" value:@"0"],
            [NSURLQueryItem queryItemWithName:@"clientHdrCapSupportedFlagsInUint32" value:@"0"],
            [NSURLQueryItem queryItemWithName:@"clientHdrCapMetaDataId" value:@"NV_STATIC_METADATA_TYPE_1"],
            [NSURLQueryItem queryItemWithName:@"clientHdrCapDisplayData" value:@"0x0x0x0x0x0x0x0x0x0x0"],
        ]];
    }
    [queryItems addObjectsFromArray:@[
        [NSURLQueryItem queryItemWithName:@"localAudioPlayMode" value:(config.playAudioOnPC ? @"1" : @"0")],
        [NSURLQueryItem queryItemWithName:@"surroundAudioInfo" value:[NSString stringWithFormat:@"%d", SURROUNDAUDIOINFO_FROM_AUDIO_CONFIGURATION(config.audioConfiguration)]],
        [NSURLQueryItem queryItemWithName:@"remoteControllersBitmap" value:[NSString stringWithFormat:@"%d", config.gamepadMask]],
        [NSURLQueryItem queryItemWithName:@"gcmap" value:[NSString stringWithFormat:@"%d", config.gamepadMask]],
        [NSURLQueryItem queryItemWithName:@"gcpersist" value:(!config.multiController ? @"1" : @"0")],
    ]];

    NSURLComponents* components = [self baseComponentsUsingHttps:YES];
    components.path = [NSString stringWithFormat:@"/%@", verb];
    components.queryItems = queryItems;
    components.percentEncodedQuery = [components.percentEncodedQuery stringByAppendingFormat:@"%s", LiGetLaunchUrlQueryParameters()];

    NSURLRequest* request = [self createRequestWithComponents:components timeout:LONG_TIMEOUT_SEC];
    if (request != nil) {
        NSString* sanitizedUrlString = request.URL.absoluteString;
        if (riKeyHex.length > 0) {
            sanitizedUrlString = [sanitizedUrlString stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"rikey=%@", riKeyHex]
                                                                               withString:@"rikey=<redacted>"];
        }
        Log(LOG_I, @"Requesting: %@", sanitizedUrlString);
    }
    // This blocks while the app is launching
    return request;
}

- (NSURLRequest*) newQuitAppRequest {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSURLComponents* components = [self baseComponentsUsingHttps:YES];
    components.path = @"/cancel";
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"uniqueid" value:_uniqueId],
    ];
    return [self createRequestWithComponents:components timeout:LONG_TIMEOUT_SEC];
}

- (NSURLRequest*) newAppAssetRequestWithAppId:(NSString *)appId {
    if (![self ensureHttpsUrlPopulated:NO] || appId == nil) {
        return nil;
    }
    
    NSURLComponents* components = [self baseComponentsUsingHttps:YES];
    components.path = @"/appasset";
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"uniqueid" value:_uniqueId],
        [NSURLQueryItem queryItemWithName:@"appid" value:appId],
        [NSURLQueryItem queryItemWithName:@"AssetType" value:@"2"],
        [NSURLQueryItem queryItemWithName:@"AssetIdx" value:@"0"],
    ];
    return [self createRequestWithComponents:components timeout:NORMAL_TIMEOUT_SEC];
}

// Returns an array containing the certificate
- (NSArray*)getCertificate:(SecIdentityRef) identity {
    SecCertificateRef certificate = nil;
    
    SecIdentityCopyCertificate(identity, &certificate);
    
    return [[NSArray alloc] initWithObjects:(__bridge_transfer id)certificate, nil];
}

// Returns the identity
- (SecIdentityRef)getClientIdentity {
    return [CryptoManager copyClientIdentity];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))completionHandler {
    if (![response isKindOfClass:[NSHTTPURLResponse class]]) {
        Log(LOG_W, @"Received non-HTTP response: %@", response);
        _requestError = [NSError errorWithDomain:NSURLErrorDomain
                                            code:NSURLErrorBadServerResponse
                                        userInfo:@{NSLocalizedDescriptionKey: @"Invalid server response"}];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    NSInteger httpStatusCode = ((NSHTTPURLResponse*)response).statusCode;
    if (httpStatusCode < 200 || httpStatusCode >= 300) {
        Log(LOG_W, @"Received unexpected HTTP status code: %ld", (long)httpStatusCode);
        _requestError = [NSError errorWithDomain:NSURLErrorDomain
                                            code:httpStatusCode
                                        userInfo:@{NSLocalizedDescriptionKey: [NSHTTPURLResponse localizedStringForStatusCode:httpStatusCode]}];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    if (response.expectedContentLength > 0 && (uint64_t)response.expectedContentLength > _requestMaxResponseSize) {
        Log(LOG_W, @"Server response length %lld exceeds maximum allowed size %lu",
            response.expectedContentLength, (unsigned long)_requestMaxResponseSize);
        _requestError = [NSError errorWithDomain:NSURLErrorDomain
                                            code:NSURLErrorDataLengthExceedsMaximum
                                        userInfo:@{NSLocalizedDescriptionKey: @"Server response exceeded maximum allowed size"}];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    Log(LOG_D, @"Received response: %@", response);
    _requestData = response.expectedContentLength > 0
        ? [NSMutableData dataWithCapacity:(NSUInteger)response.expectedContentLength]
        : [NSMutableData data];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (_requestError != nil) {
        return;
    }
    if (data.length > _requestMaxResponseSize - _requestData.length) {
        Log(LOG_W, @"Server response exceeded maximum allowed size %lu", (unsigned long)_requestMaxResponseSize);
        _requestError = [NSError errorWithDomain:NSURLErrorDomain
                                            code:NSURLErrorDataLengthExceedsMaximum
                                        userInfo:@{NSLocalizedDescriptionKey: @"Server response exceeded maximum allowed size"}];
        _requestData = nil;
        [dataTask cancel];
        return;
    }
    [_requestData appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (_requestError == nil && error != nil) {
        Log(LOG_D, @"Connection error: %@", error);
        _requestError = error;
    }
    dispatch_semaphore_signal(_requestLock);
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * __nullable))completionHandler {
    Log(LOG_W, @"Refusing HTTP redirect to %@", request.URL.host);
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(nonnull void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential * __nullable))completionHandler {
    // Allow untrusted server certificates
    if([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust])
    {
        NSData* expectedCert = _isRawRequest ? _requestPinnedCert : _serverCert;
        if (expectedCert == nil) {
            if (_isRawRequest || _preferHttps) {
                // CA-issued cert: enforce standard OS CA and hostname validation
                completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
                return;
            }
            
            Log(LOG_E, @"HTTPS request has neither a pinned cert nor CA trust enabled");
            _requestCertMismatch = YES;
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, NULL);
            return;
        }
        
        CFArrayRef certChain = SecTrustCopyCertificateChain(challenge.protectionSpace.serverTrust);
        if (certChain == NULL || CFArrayGetCount(certChain) != 1) {
            Log(LOG_E, @"Server certificate count mismatch");
            if (certChain != NULL) {
                CFRelease(certChain);
            }
            _requestCertMismatch = YES;
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, NULL);
            return;
        }
        
        SecCertificateRef actualCert = (SecCertificateRef)CFArrayGetValueAtIndex(certChain, 0);
        if (actualCert == NULL) {
            Log(LOG_E, @"Server certificate parsing error");
            CFRelease(certChain);
            _requestCertMismatch = YES;
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, NULL);
            return;
        }
        
        CFDataRef actualCertData = SecCertificateCopyData(actualCert);
        CFRelease(certChain);
        if (actualCertData == nil) {
            Log(LOG_E, @"Server certificate data parsing error");
            _requestCertMismatch = YES;
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, NULL);
            return;
        }
        
        NSData* actualCertNsData = (__bridge_transfer NSData*)actualCertData;
        if (![CryptoManager derCert:actualCertNsData matchesPinnedSelfSignedDerCert:expectedCert]) {
            Log(LOG_E, @"Server certificate mismatch");
            _requestCertMismatch = YES;
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, NULL);
            return;
        }
        
        if (!_isRawRequest && _serverCert != nil && ![actualCertNsData isEqualToData:_serverCert]) {
            _renewedServerCert = actualCertNsData;
        }
        
        // Allow TLS handshake to proceed
        completionHandler(NSURLSessionAuthChallengeUseCredential,
                          [NSURLCredential credentialForTrust: challenge.protectionSpace.serverTrust]);
    }
    // Respond to client certificate challenge with our certificate
    else if ([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodClientCertificate])
    {
        SecIdentityRef identity = [self getClientIdentity];
        if (identity == NULL) {
            Log(LOG_E, @"Failed to load client certificate identity");
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
            return;
        }
        NSArray* certArray = [self getCertificate:identity];
        NSURLCredential* newCredential = [NSURLCredential credentialWithIdentity:identity certificates:certArray persistence:NSURLCredentialPersistenceNone];
        CFRelease(identity);
        completionHandler(NSURLSessionAuthChallengeUseCredential, newCredential);
    }
    else
    {
        Log(LOG_W, @"Rejecting unexpected authentication challenge: %@", challenge.protectionSpace.authenticationMethod);
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, NULL);
    }
}

@end
