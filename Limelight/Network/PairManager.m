//
//  PairManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "PairManager.h"
#import "CryptoManager.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "ServerInfoResponse.h"
#import "TemporaryHost.h"

#include "Limelight.h"

@implementation PairManager {
    HttpManager* _httpManager;
    TemporaryHost* _host;
    NSData* _clientCert;
    id<PairCallback> _callback;
}

- (id) initWithManager:(HttpManager*)httpManager host:(TemporaryHost*)host clientCert:(NSData*)clientCert callback:(id<PairCallback>)callback {
    self = [super init];
    _httpManager = httpManager;
    _host = host;
    _clientCert = clientCert;
    _callback = callback;
    return self;
}

- (void) dispatchToCallback:(void (^)(id<PairCallback> callback))block {
    if (self.isCancelled) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.isCancelled) {
            return;
        }
        id<PairCallback> callback;
        @synchronized (self) {
            callback = self->_callback;
        }
        if (callback != nil) {
            block(callback);
        }
    });
}

- (void) cancel {
    [super cancel];
    @synchronized (self) {
        _callback = nil;
    }
    [_httpManager cancel];
}

- (void) main {
    if (self.isCancelled) {
        return;
    }

    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
    [_httpManager executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[_httpManager newServerInfoRequest:false]
                                               fallbackError:401 fallbackRequest:[_httpManager newHttpServerInfoRequest]]];
    if (self.isCancelled) {
        return;
    }

    if ([serverInfoResp isStatusOk]) {
        NSInteger parsedPort = 0;
        unsigned short serverHttpsPort = ([serverInfoResp getIntTag:TAG_HTTPS_PORT value:&parsedPort] && parsedPort > 0)
            ? (unsigned short)parsedPort
            : 47984;
        BOOL isCaTrusted = [TemporaryHost isCaTrustedServerId:[_httpManager expectedServerId]];
        if ([_httpManager httpsPort] == 0) {
            [_httpManager setHttpsPort:serverHttpsPort];
        } else if (isCaTrusted && [_httpManager httpsPort] != serverHttpsPort) {
            Log(LOG_W, @"Unexpected HttpsPort change for CA-trusted host during pairing (%u -> %u)",
                [_httpManager httpsPort], serverHttpsPort);
            [self dispatchToCallback:^(id<PairCallback> callback) {
                [callback pairFailed:@"Server HTTPS port changed unexpectedly"];
            }];
            return;
        } else if (!isCaTrusted && [_httpManager httpsPort] != serverHttpsPort) {
            [_httpManager setHttpsPort:serverHttpsPort];
        }
        if (![[serverInfoResp getStringTag:@"PairStatus"] isEqual:@"1"]) {
            NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
            if (appversion == nil || [appversion length] == 0) {
                [self dispatchToCallback:^(id<PairCallback> callback) {
                    [callback pairFailed:@"Missing XML element"];
                }];
                return;
            }
            NSString* PIN = [self generatePIN];
            if (PIN == nil) {
                [self dispatchToCallback:^(id<PairCallback> callback) {
                    [callback pairFailed:@"Failed to generate PIN"];
                }];
                return;
            }
            [self dispatchToCallback:^(id<PairCallback> callback) {
                [callback startPairing:PIN];
            }];
            if (self.isCancelled) {
                return;
            }
            [self initiatePairWithPin:PIN forAppVersion:appversion withState:[serverInfoResp getStringTag:@"state"]];
        } else {
            TemporaryHost* host = _host;
            [self dispatchToCallback:^(id<PairCallback> callback) {
                [callback alreadyPairedForHost:host];
            }];
        }
    }
    else {
        NSString* statusMessage = serverInfoResp.statusMessage;
        [self dispatchToCallback:^(id<PairCallback> callback) {
            [callback pairFailed:statusMessage];
        }];
    }
}

- (void) finishPairing:(UIBackgroundTaskIdentifier)bgId withError:(NSString*)errorMsg {
    if (bgId != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:bgId];
    }
    
    [self dispatchToCallback:^(id<PairCallback> callback) {
        [callback pairFailed:errorMsg];
    }];
}

- (void) finishPairing:(UIBackgroundTaskIdentifier)bgId withSuccess:(NSData*)derCertBytes {
    if (bgId != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:bgId];
    }
    
    TemporaryHost* host = _host;
    [self dispatchToCallback:^(id<PairCallback> callback) {
        [callback pairSuccessful:derCertBytes forHost:host];
    }];
}

// All codepaths must call finishPairing exactly once before returning!
- (void) initiatePairWithPin:(NSString*)PIN forAppVersion:(NSString*)appVersion withState:(NSString*)state {
    Log(LOG_I, @"Pairing with server version %@ in state %@", appVersion, state);
    
    // Start a background task to help prevent the app from being killed
    // while pairing is in progress.
    UIBackgroundTaskIdentifier bgId = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"Pairing PC" expirationHandler:^{
        Log(LOG_W, @"Background pairing time has expired!");
    }];

    NSData* clientKeyData = [CryptoManager readKeyFromFile];
    NSString* clientCertPem = _clientCert != nil ? [[NSString alloc] initWithData:_clientCert encoding:NSUTF8StringEncoding] : nil;
    NSString* clientKeyPem = clientKeyData != nil ? [[NSString alloc] initWithData:clientKeyData encoding:NSUTF8StringEncoding] : nil;
    if (clientCertPem == nil || clientKeyPem == nil) {
        [self finishPairing:bgId withError:@"Failed to load client certificate or key"];
        return;
    }

    __block NSString* deviceName = nil;
    if ([NSThread isMainThread]) {
        deviceName = [UIDevice currentDevice].name;
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            deviceName = [UIDevice currentDevice].name;
        });
    }
    
    // The device name must be suitably escaped for inclusion in a URL query parameter
    NSCharacterSet* allowedCharacters = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSString* encodedDeviceName = [deviceName stringByAddingPercentEncodingWithAllowedCharacters:allowedCharacters];

    [_httpManager setUseTrueUid:(state != nil && ![state containsString:@"MJOLNIR"])];

    NSString* expectedServerId = [_httpManager expectedServerId];
    NSString* serverAddress = [_httpManager hostAddress];
    BOOL isCaTrusted = [TemporaryHost isCaTrustedServerId:expectedServerId];

    PAIRING_CONFIG config = { 0 };
    config.pin = [PIN UTF8String];
    config.clientCertPem = [clientCertPem UTF8String];
    config.clientKeyPem = [clientKeyPem UTF8String];
    config.uniqueId = [[_httpManager uniqueId] UTF8String];
    config.clientDeviceName = [encodedDeviceName UTF8String];
    config.appVersion = [appVersion UTF8String];
    if (expectedServerId.length > 0) {
        config.expectedServerId = [expectedServerId UTF8String];
        config.serverAddress = [serverAddress UTF8String];
        config.httpsPort = [_httpManager httpsPort];
    }

    PPAIRING_CONTEXT ctx = LiAllocatePairingContext(&config);
    if (ctx == NULL) {
        [self finishPairing:bgId withError:@"Failed to initialize pairing"];
        return;
    }

    NSData* prevBody = nil;
    NSData* pinnedServerCert = nil;
    NSString* transportError = nil;
    int status = LI_PS_FAILED;

    while (!self.isCancelled) {
        PHTTP_REQUEST_DATA req = NULL;
        const uint8_t* prevBodyPtr = prevBody != nil && [prevBody length] > 0 ? (const uint8_t*)[prevBody bytes] : NULL;
        status = LiNextPairingStep(ctx, &req, prevBodyPtr, prevBody != nil ? (size_t)[prevBody length] : 0);
        if (status != LI_PS_SEND_REQ || req == NULL) {
            if (req != NULL) {
                LiFreeHttpRequestData(req);
            }
            break;
        }

        prevBody = nil;

        if (req->useHttps) {
            if (req->unverifiedCertPem != NULL) {
                NSData* certPemData = [NSData dataWithBytes:req->unverifiedCertPem length:strlen(req->unverifiedCertPem)];
                pinnedServerCert = [CryptoManager pemToDer:certPemData];
                if (pinnedServerCert == nil) {
                    Log(LOG_E, @"Failed to parse plaincert");
                    if (transportError == nil) {
                        transportError = @"Server certificate invalid";
                    }
                    LiFreeHttpRequestData(req);
                    continue;
                }
            } else {
                if (!isCaTrusted) {
                    Log(LOG_E, @"Missing unverified server certificate for HTTPS pairing request");
                    if (transportError == nil) {
                        transportError = @"Server certificate missing";
                    }
                    LiFreeHttpRequestData(req);
                    continue;
                }
                // CA-issued cert: pass nil so HttpManager enforces full OS CA and hostname validation.
                pinnedServerCert = nil;
            }
        }

        NSString* path = req->path != NULL ? [NSString stringWithUTF8String:req->path] : nil;
        NSString* query = req->query != NULL ? [NSString stringWithUTF8String:req->query] : nil;
        NSData* postBody = req->postBody != NULL ? [NSData dataWithBytes:req->postBody length:req->postBodyLength] : nil;
        NSString* contentType = req->contentType != NULL ? [NSString stringWithUTF8String:req->contentType] : nil;
        BOOL useHttps = req->useHttps;
        uint32_t timeoutMs = req->timeoutMs;
        LiFreeHttpRequestData(req);

        NSError* reqError = nil;
        NSData* respData = [_httpManager executeRawRequestWithPath:path
                                                             query:query
                                                          useHttps:useHttps
                                                          postBody:postBody
                                                       contentType:contentType
                                                         timeoutMs:timeoutMs
                                                        pinnedCert:(useHttps ? pinnedServerCert : nil)
                                                             error:&reqError];
        if (respData == nil) {
            if (transportError == nil && reqError != nil) {
                transportError = [reqError localizedDescription];
            }
            continue;
        }

        if (self.isCancelled) {
            break;
        }

        prevBody = respData;
    }

    LiFreePairingContext(ctx);

    if (self.isCancelled) {
        if (bgId != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:bgId];
        }
        return;
    }

    switch (status) {
        case LI_PS_OK:
            if (!isCaTrusted && pinnedServerCert == nil) {
                [self finishPairing:bgId withError:@"Server certificate missing"];
            } else {
                [self finishPairing:bgId withSuccess:pinnedServerCert];
            }
            break;
        case LI_PS_SERVER_ID_MISMATCH:
            [self finishPairing:bgId withError:@"Server identity mismatch during pairing"];
            break;
        case LI_PS_INCORRECT_PIN:
            [self finishPairing:bgId withError:@"Incorrect PIN"];
            break;
        case LI_PS_ALREADY_IN_PROGRESS:
            [self finishPairing:bgId withError:@"Another pairing attempt is already in progress."];
            break;
        case LI_PS_CRYPTO_ERROR:
            [self finishPairing:bgId withError:@"Pairing failed due to a cryptographic error"];
            break;
        case LI_PS_INVALID_RESP:
            [self finishPairing:bgId withError:@"Invalid response from server"];
            break;
        case LI_PS_MISSING_RESP:
            [self finishPairing:bgId withError:(transportError != nil ? transportError : @"No response from server")];
            break;
        case LI_PS_SERVER_ERROR:
            // GFE does not allow pairing while a server is busy, but Sunshine does. We give it a try and display the busy error if it fails.
            if ([state containsString:@"MJOLNIR"] && [state hasSuffix:@"_SERVER_BUSY"]) {
                [self finishPairing:bgId withError:@"You cannot pair while a previous session is still running on the host PC. Quit any running games or reboot the host PC, then try pairing again."];
            } else {
                [self finishPairing:bgId withError:@"Pairing was declined by the target."];
            }
            break;
        case LI_PS_FAILED:
        default:
            [self finishPairing:bgId withError:@"Pairing failed"];
            break;
    }
}

- (NSString*) generatePIN {
    char* pin = LiGeneratePairingPin();
    if (pin == NULL) {
        return nil;
    }
    NSString* PIN = [NSString stringWithUTF8String:pin];
    LiFreePairingPin(pin);
    return PIN;
}

@end
