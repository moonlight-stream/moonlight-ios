//
//  DiscoveryWorker.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "DiscoveryWorker.h"
#import "DiscoveryManager.h"
#import "CryptoManager.h"
#import "Utils.h"
#import "HttpManager.h"
#import "ServerInfoResponse.h"
#import "HttpRequest.h"
#import "DataManager.h"

#define IDENTITY_POLL_TIMEOUT_MS 2000

@implementation DiscoveryWorker {
    TemporaryHost* _host;
    __weak DiscoveryManager* _discoveryManager;
}

static const float POLL_RATE = 2.0f; // Poll every 2 seconds

- (id) initWithHost:(TemporaryHost*)host {
    return [self initWithHost:host discoveryManager:nil];
}

- (id) initWithHost:(TemporaryHost*)host discoveryManager:(DiscoveryManager*)discoveryManager {
    self = [super init];
    _host = host;
    _discoveryManager = discoveryManager;
    return self;
}

- (TemporaryHost*) getHost {
    return _host;
}

- (void)main {
    while (!self.cancelled) {
        [self discoverHost];
        if (!self.cancelled) {
            [NSThread sleepForTimeInterval:POLL_RATE];
        }
    }
}

- (NSArray*) getHostAddressList {
    NSMutableArray *array = [[NSMutableArray alloc] initWithCapacity:5];

    if (_host.activeAddress != nil) {
        [array addObject:_host.activeAddress];
    }
    if ([_host isCaTrustedIdentity]) {
        // For CA-trusted hosts, try the verified manual DNS hostname ahead of IP literals
        if (_host.address != nil) {
            [array addObject:_host.address];
        }
        if (_host.localAddress != nil) {
            [array addObject:_host.localAddress];
        }
    } else {
        if (_host.localAddress != nil) {
            [array addObject:_host.localAddress];
        }
        if (_host.address != nil) {
            [array addObject:_host.address];
        }
    }
    if (_host.externalAddress != nil) {
        [array addObject:_host.externalAddress];
    }
    if (_host.ipv6Address != nil) {
        [array addObject:_host.ipv6Address];
    }
    
    // Remove duplicate addresses from the list.
    // This is done using an array rather than a set
    // to preserve insertion order of addresses.
    for (int i = 0; i < [array count]; i++) {
        NSString *addr1 = [array objectAtIndex:i];
        
        for (int j = 1; j < [array count]; j++) {
            if (i == j) {
                continue;
            }
            
            NSString *addr2 = [array objectAtIndex:j];
            
            if ([addr1 isEqualToString:addr2]) {
                // Remove the last address
                [array removeObjectAtIndex:j];
                
                // Begin searching again from the start
                i = -1;
                break;
            }
        }
    }
    
    return array;
}

- (void) discoverHost {
    BOOL receivedResponse = NO;
    NSArray *addresses = [self getHostAddressList];
    
    Log(LOG_D, @"%@ has %d unique addresses", _host.name, [addresses count]);
    
    // Give the PC 2 tries to respond before declaring it offline if we've seen it before.
    // If this is an unknown PC, update the status after 1 attempt to get the UI refreshed quickly.
    for (int i = 0; i < (_host.state == StateUnknown ? 1 : 2); i++) {
        for (NSString *address in addresses) {
            if (self.cancelled) {
                // Get out without updating the status because
                // it might not have finished checking the various
                // addresses
                return;
            }
            
            BOOL isCaTrusted = [_host isCaTrustedIdentity];
            unsigned short initialHttpsPort = (_host.state == StateOnline && [address isEqualToString:_host.activeAddress])
                ? _host.httpsPort
                : 0;
            BOOL useTrueUid = _host.uuid.length > 0 && !_host.isNvidiaServerSoftware;
            HttpManager* hMan = [[HttpManager alloc] initWithAddress:address
                                                           httpsPort:initialHttpsPort
                                                          serverCert:(isCaTrusted ? nil : _host.serverCert)
                                                          useTrueUid:useTrueUid
                                                         preferHttps:isCaTrusted];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp
                                                               withUrlRequest:[hMan newServerInfoRequest:true]
                                                                fallbackError:401
                                                              fallbackRequest:[hMan newHttpServerInfoRequest:true]]];
            if (![serverInfoResp isStatusOk]) {
                continue;
            }
            
            NSInteger parsedHttpsPort = 0;
            unsigned short responseHttpsPort = ([serverInfoResp getIntTag:TAG_HTTPS_PORT value:&parsedHttpsPort] && parsedHttpsPort > 0)
                ? (unsigned short)parsedHttpsPort
                : 47984;
            unsigned short verifiedHttpsPort = responseHttpsPort;
            NSString* responseLegacyUniqueId = [[serverInfoResp getStringTag:TAG_UNIQUE_ID] trim];
            
            if (_host.serverId.length == 0) {
                // Unmigrated legacy host: verify legacy uniqueid once, then migrate to the new identity
                if (![responseLegacyUniqueId isEqualToString:_host.uuid]) {
                    Log(LOG_I, @"Received response from incorrect legacy host: %@ expected: %@", responseLegacyUniqueId, _host.uuid);
                    continue;
                }
                
                NSString* verifiedServerId = [CryptoManager fetchVerifiedServerIdentityForAddress:address
                                                                                        httpsPort:verifiedHttpsPort
                                                                                        timeoutMs:IDENTITY_POLL_TIMEOUT_MS
                                                                                           status:NULL];
                if (verifiedServerId.length == 0) {
                    continue;
                }
                
                if (![CryptoManager legacyPairedDerCert:_host.serverCert
                                        matchesIdentity:verifiedServerId
                                             forAddress:address
                                              httpsPort:verifiedHttpsPort]) {
                    Log(LOG_W, @"Saved legacy certificate for %@ does not match verified identity at %@", _host.name, address);
                    continue;
                }
                
                DiscoveryManager* discoveryManager = _discoveryManager;
                if (discoveryManager != nil) {
                    TemporaryHost* owner = [discoveryManager findHostByServerId:verifiedServerId];
                    if (owner != nil && owner != _host) {
                        Log(LOG_W, @"Refusing to migrate %@ to server ID already owned by %@", _host.name, owner.name);
                        continue;
                    }
                }
                
                if ([TemporaryHost isCaTrustedServerId:verifiedServerId]) {
                    // Re-verify over OS-CA-trusted HTTPS so we don't accept stale pinned-cert or HTTP-only state
                    [hMan setPreferHttps:YES];
                    [hMan setServerCert:nil];
                    [hMan setHttpsPort:verifiedHttpsPort];
                    serverInfoResp = [[ServerInfoResponse alloc] init];
                    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp
                                                                       withUrlRequest:[hMan newServerInfoRequest:true]
                                                                        fallbackError:401
                                                                      fallbackRequest:[hMan newHttpServerInfoRequest:true]]];
                    if (![serverInfoResp isStatusOk]) {
                        continue;
                    }
                    NSString* httpsLegacyUniqueId = [[serverInfoResp getStringTag:TAG_UNIQUE_ID] trim];
                    if (![httpsLegacyUniqueId isEqualToString:_host.uuid]) {
                        continue;
                    }
                    NSInteger parsedRecheckedPort = 0;
                    unsigned short recheckedHttpsPort = ([serverInfoResp getIntTag:TAG_HTTPS_PORT value:&parsedRecheckedPort] && parsedRecheckedPort > 0)
                        ? (unsigned short)parsedRecheckedPort
                        : 47984;
                    if (recheckedHttpsPort != verifiedHttpsPort) {
                        Log(LOG_W, @"HTTPS serverinfo reported unexpected HttpsPort %u while migrating CA-trusted host %@ (expected %u)",
                            recheckedHttpsPort, _host.name, verifiedHttpsPort);
                        continue;
                    }
                    _host.serverCert = nil;
                }
                
                _host.serverId = verifiedServerId;
                Log(LOG_I, @"Migrated host %@ to server ID %@", _host.name, verifiedServerId);
            } else if (isCaTrusted) {
                if (initialHttpsPort == 0) {
                    // For CA-trusted hosts, verify the CA identity whenever we rediscovered the HTTPS port.
                    if ([hMan httpsPort] != 0 && responseHttpsPort != [hMan httpsPort]) {
                        Log(LOG_W, @"HTTPS serverinfo reported unexpected HttpsPort %u for CA-trusted host %@ (expected %u)",
                            responseHttpsPort, _host.name, [hMan httpsPort]);
                        continue;
                    }
                    NSString* verifiedServerId = [CryptoManager fetchVerifiedServerIdentityForAddress:address
                                                                                            httpsPort:verifiedHttpsPort
                                                                                            timeoutMs:IDENTITY_POLL_TIMEOUT_MS
                                                                                               status:NULL];
                    if (verifiedServerId.length == 0 || ![verifiedServerId isEqualToString:_host.serverId]) {
                        Log(LOG_I, @"Found unexpected PC at %@ looking for %@", address, _host.name);
                        continue;
                    }
                } else if (responseHttpsPort != initialHttpsPort) {
                    // Steady-state poll returned a different HTTPS port than the one bound to this CA identity
                    Log(LOG_W, @"Unexpected HttpsPort change for CA-trusted host %@ (%u -> %u)",
                        _host.name, initialHttpsPort, responseHttpsPort);
                    continue;
                }
            } else if (_host.serverCert == nil) {
                // Unpaired self-signed host: prove private-key possession matches our stored SPKI serverId
                NSString* verifiedServerId = [CryptoManager fetchVerifiedServerIdentityForAddress:address
                                                                                        httpsPort:verifiedHttpsPort
                                                                                        timeoutMs:IDENTITY_POLL_TIMEOUT_MS
                                                                                           status:NULL];
                if (verifiedServerId.length == 0 || ![verifiedServerId isEqualToString:_host.serverId]) {
                    Log(LOG_I, @"Found unexpected PC at %@ looking for %@", address, _host.name);
                    continue;
                }
            }
            // Else: paired self-signed host — HttpManager enforced pinned serverCert over HTTPS (no HTTP fallback on TLS error)
            
            if (self.cancelled) {
                return;
            }
            
            receivedResponse = YES;
            _host.activeAddress = address;
            [serverInfoResp populateHost:_host];
            
            // Update the database using the response (without resurrecting deleted hosts)
            DataManager *dataManager = [[DataManager alloc] init];
            [dataManager updateExistingHost:_host];
            break;
        }
        
        if (receivedResponse) {
            Log(LOG_D, @"Received serverinfo response on try %d", i);
            break;
        }
    }

    if (!receivedResponse && !self.cancelled) {
        _host.state = StateOffline;
    } else if (receivedResponse) {
        _host.state = StateOnline;
    }
    if (receivedResponse) {
        Log(LOG_D, @"Received response from: %@\n{\n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t serverId:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", _host.name, _host.address, _host.localAddress, _host.externalAddress, _host.ipv6Address, _host.uuid, _host.serverId, _host.mac, _host.pairState, _host.state, _host.activeAddress);
    }
}

@end
