//
//  DiscoveryManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/1/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "DiscoveryManager.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Utils.h"
#import "DataManager.h"
#import "DiscoveryWorker.h"
#import "ServerInfoResponse.h"

#include <Limelight.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <netdb.h>

#define IDENTITY_ADD_TIMEOUT_MS 5000

@implementation DiscoveryManager {
    NSMutableArray* _hostQueue;
    NSMutableSet* _pausedHosts;
    id<DiscoveryCallback> _callback;
    MDNSManager* _mdnsMan;
    NSOperationQueue* _opQueue;
    NSData* _cert;
    BOOL shouldDiscover;
}

- (id)initWithHosts:(NSArray *)hosts andCallback:(id<DiscoveryCallback>)callback {
    self = [super init];
    
    // Using addHostToDiscovery ensures no duplicates
    // will make it into the list from the database
    _callback = callback;
    shouldDiscover = NO;
    _hostQueue = [NSMutableArray array];
    _pausedHosts = [NSMutableSet set];
    for (TemporaryHost* host in hosts)
    {
        [self addHostToDiscovery:host];
    }
    [_callback updateAllHosts:_hostQueue];
    
    _opQueue = [[NSOperationQueue alloc] init];
    _mdnsMan = [[MDNSManager alloc] initWithCallback:self];
    [CryptoManager generateKeyPairUsingSSL];
    _cert = [CryptoManager readCertFromFile];
    return self;
}

+ (BOOL) isAddressLAN:(in_addr_t)addr {
    addr = htonl(addr);
    
    // 10.0.0.0/8
    if ((addr & 0xFF000000) == 0x0A000000) {
        return YES;
    }
    // 172.16.0.0/12
    else if ((addr & 0xFFF00000) == 0xAC100000) {
        return YES;
    }
    // 192.168.0.0/16
    else if ((addr & 0xFFFF0000) == 0xC0A80000) {
        return YES;
    }
    // 169.254.0.0/16
    else if ((addr & 0xFFFF0000) == 0xA9FE0000) {
        return YES;
    }
    // 100.64.0.0/10 - RFC6598 official CGN address (shouldn't see this in a LAN)
    else if ((addr & 0xFFC00000) == 0x64400000) {
        return YES;
    }
    
    return NO;
}

// This ensures that only RFC 1918 IPv4 addresses can be passed to
// the Add PC dialog. This is required to comply with Apple App Store
// Guideline 4.2.7a.
+ (BOOL) isProhibitedAddress:(NSString*)address {
#ifdef ENABLE_APP_STORE_RESTRICTIONS
    NSString* unbracketedAddress = [Utils addressPortStringToAddress:address] ?: address;
    struct addrinfo hints;
    struct addrinfo* result;
    int err;
    
    // We're explicitly using AF_INET here because we don't want to
    // ever receive a synthesized IPv6 address here, even on NAT64.
    // IPv6 addresses are not restricted here because we cannot easily
    // tell whether they are local or not.
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    err = getaddrinfo([unbracketedAddress UTF8String], NULL, &hints, &result);
    if (err != 0 || result == NULL) {
        Log(LOG_W, @"getaddrinfo(%@) failed: %d", unbracketedAddress, err);
        return NO;
    }
    
    if (result->ai_family != AF_INET) {
        // This should never happen due to our hints
        assert(result->ai_family == AF_INET);
        Log(LOG_W, @"Unexpected address family: %d", result->ai_family);
        freeaddrinfo(result);
        return NO;
    }
    
    BOOL ret = ![DiscoveryManager isAddressLAN:((struct sockaddr_in*)result->ai_addr)->sin_addr.s_addr];
    freeaddrinfo(result);

    return ret;
#else
    return NO;
#endif
}

- (ServerInfoResponse*) getServerInfoResponseForAddress:(NSString*)address {
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:address httpsPort:0 serverCert:nil];
    ServerInfoResponse* serverInfoResponse = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResponse withUrlRequest:[hMan newHttpServerInfoRequest:false]]];
    return serverInfoResponse;
}

- (void) discoverHost:(NSString *)hostAddress withCallback:(void (^)(TemporaryHost *, NSString*))callback {
    BOOL prohibitedAddress = [DiscoveryManager isProhibitedAddress:hostAddress];
    NSString* prohibitedAddressMessage = [NSString stringWithFormat: @"Moonlight only supports adding PCs on your local network on %s.",
    #if TARGET_OS_TV
                                   "tvOS"
    #else
                                   "iOS"
    #endif
                             ];
    ServerInfoResponse* serverInfoResponse = [self getServerInfoResponseForAddress:hostAddress];
    
    TemporaryHost* host = nil;
    if ([serverInfoResponse isStatusOk]) {
        host = [[TemporaryHost alloc] init];
        host.activeAddress = host.address = hostAddress;
        host.state = StateOnline;
        [serverInfoResponse populateHost:host];
        unsigned short verifiedHttpsPort = host.httpsPort;
        NSString* httpLegacyUniqueId = host.legacyUniqueId;
        
        int idStatus = LI_SID_FAILED;
        NSString* verifiedServerId = [CryptoManager fetchVerifiedServerIdentityForAddress:hostAddress
                                                                                httpsPort:verifiedHttpsPort
                                                                                timeoutMs:IDENTITY_ADD_TIMEOUT_MS
                                                                                   status:&idStatus];
        if (verifiedServerId.length == 0) {
            Log(LOG_W, @"Failed to verify server identity for %@ HTTPS port %u (status=%d)",
                hostAddress, verifiedHttpsPort, idStatus);
            if (idStatus == LI_SID_VERIFY_TRUST || idStatus == LI_SID_HOST_MISMATCH) {
                callback(nil, @"Failed to verify the server's TLS certificate.");
            } else {
                callback(nil, @"Could not connect to host.\n\nIf you're hosting using GeForce Experience, make sure you've enabled the toggle on the SHIELD tab.\n\nIf you're hosting using Sunshine, ensure it is running properly. If you're using a non-default port, you will need to include that here.");
            }
            return;
        }
        
        host.uuid = verifiedServerId;
        host.serverId = verifiedServerId;
        
        TemporaryHost* existingHost = [self findHostByServerId:verifiedServerId];
        if (existingHost == nil) {
            existingHost = [self findMatchingLegacyHost:httpLegacyUniqueId
                                                address:hostAddress
                                              httpsPort:verifiedHttpsPort
                                       verifiedServerId:verifiedServerId];
        }
        
        BOOL isCaTrusted = [TemporaryHost isCaTrustedServerId:verifiedServerId];
        NSData* existingCert = nil;
        if (existingHost != nil && !isCaTrusted) {
            @synchronized (existingHost) {
                existingCert = existingHost.serverCert;
            }
        }
        BOOL needsHttpsServerInfo = isCaTrusted || existingCert != nil;
        if (needsHttpsServerInfo) {
            HttpManager* httpsMan = [[HttpManager alloc] initWithAddress:hostAddress
                                                               httpsPort:verifiedHttpsPort
                                                              serverCert:(isCaTrusted ? nil : existingCert)
                                                              useTrueUid:!host.isNvidiaServerSoftware
                                                             preferHttps:isCaTrusted];
            ServerInfoResponse* httpsResp = [[ServerInfoResponse alloc] init];
            [httpsMan executeRequestSynchronously:[HttpRequest requestForResponse:httpsResp
                                                                   withUrlRequest:[httpsMan newServerInfoRequest:false]
                                                                    fallbackError:401
                                                                  fallbackRequest:[httpsMan newHttpServerInfoRequest:false]]];
            if (![httpsResp isStatusOk]) {
                Log(LOG_W, @"Failed HTTPS serverinfo verification for %@: %@", hostAddress, httpsResp.statusMessage);
                callback(nil, @"Failed to verify server over HTTPS.");
                return;
            }
            NSString* httpsLegacyUniqueId = [[httpsResp getStringTag:TAG_UNIQUE_ID] trim];
            if (httpLegacyUniqueId.length > 0 && ![httpsLegacyUniqueId isEqualToString:httpLegacyUniqueId]) {
                Log(LOG_W, @"HTTPS serverinfo uniqueid mismatch for %@: %@ != %@", hostAddress, httpsLegacyUniqueId, httpLegacyUniqueId);
                callback(nil, @"Failed to verify server identity over HTTPS.");
                return;
            }
            if (isCaTrusted) {
                NSInteger parsedPort = 0;
                unsigned short httpsRespPort = ([httpsResp getIntTag:TAG_HTTPS_PORT value:&parsedPort] && parsedPort > 0)
                    ? (unsigned short)parsedPort
                    : 47984;
                if (httpsRespPort != verifiedHttpsPort) {
                    Log(LOG_W, @"HTTPS serverinfo reported unexpected HttpsPort %u for CA-trusted host %@ (expected %u)",
                        httpsRespPort, hostAddress, verifiedHttpsPort);
                    callback(nil, @"Server HTTPS port mismatch.");
                    return;
                }
            }
            [httpsResp populateHost:host];
            if (!isCaTrusted && [httpsMan serverCert] != nil && ![existingCert isEqualToData:[httpsMan serverCert]]) {
                host.serverCert = [httpsMan serverCert];
            }
        }
        
        // Check if this is a new PC
        if (existingHost == nil) {
            // Enforce LAN restriction for App Store Guideline 4.2.7a
            if ([DiscoveryManager isProhibitedAddress:hostAddress]) {
                // We have a prohibited address. This might be because the user specified their WAN address
                // instead of their LAN address. If that's the case, we'll try their LAN address and if we
                // can reach it through that address, we'll allow it.
                ServerInfoResponse* lanInfo = [self getServerInfoResponseForAddress:host.localAddress];
                if ([lanInfo isStatusOk]) {
                    TemporaryHost* lanHost = [[TemporaryHost alloc] init];
                    [lanInfo populateHost:lanHost];
                    
                    if (isCaTrusted) {
                        // CA cert SAN won't match a LAN IP literal, so compare legacyUniqueId
                        if (lanHost.legacyUniqueId.length == 0 || ![lanHost.legacyUniqueId isEqualToString:httpLegacyUniqueId]) {
                            prohibitedAddress = YES;
                        } else {
                            prohibitedAddress = NO;
                        }
                    } else {
                        NSString* lanVerifiedId = [CryptoManager fetchVerifiedServerIdentityForAddress:host.localAddress
                                                                                             httpsPort:lanHost.httpsPort
                                                                                             timeoutMs:IDENTITY_ADD_TIMEOUT_MS
                                                                                                status:NULL];
                        if (lanVerifiedId.length == 0 || ![lanVerifiedId isEqualToString:host.serverId]) {
                            // This is a different host, so it's prohibited
                            prohibitedAddress = YES;
                        } else {
                            // This is the same host that is reachable on the LAN
                            prohibitedAddress = NO;
                        }
                    }
                }
                else {
                    // LAN request failed, so it's a prohibited address
                    prohibitedAddress = YES;
                }
            }
            else {
                // It's an RFC 1918 IPv4 address or IPv6 address which counts as LAN
                prohibitedAddress = NO;
            }
            
            if (prohibitedAddress) {
                callback(nil, prohibitedAddressMessage);
                return;
            }
            else {
                NSString* unbracketedHostAddress = [Utils addressPortStringToAddress:hostAddress] ?: hostAddress;
                if ([DiscoveryManager isAddressLAN:inet_addr([unbracketedHostAddress UTF8String])]) {
                    // Don't send a STUN request if we're connected to a VPN. We'll likely get the VPN
                    // gateway's external address rather than the external address of the LAN.
                    if (![Utils isActiveNetworkVPN]) {
                        // This host was discovered over a permissible LAN address, so we can update our
                        // external address for this host.
                        struct in_addr wanAddr;
                        int err = LiFindExternalAddressIP4("stun.moonlight-stream.org", 3478, &wanAddr.s_addr);
                        if (err == 0) {
                            char addrStr[INET_ADDRSTRLEN];
                            inet_ntop(AF_INET, &wanAddr, addrStr, sizeof(addrStr));
                            host.externalAddress = [NSString stringWithFormat: @"%s", addrStr];
                        }
                    }
                }
            }
        }
        
        TemporaryHost* committedHost = nil;
        BOOL addedNew = NO;
        if (![self commitDiscoveredHost:host
                                address:hostAddress
                      verifiedHttpsPort:verifiedHttpsPort
                       verifiedServerId:verifiedServerId
                            isCaTrusted:isCaTrusted
                            initialCert:existingCert
                   needsHttpsServerInfo:needsHttpsServerInfo
                               fastFail:NO
                       committedHostOut:&committedHost
                            addedNewOut:&addedNew]) {
            callback(nil, @"Failed to verify server over HTTPS.");
            return;
        }
        
        DataManager* dataManager = [[DataManager alloc] init];
        if (addedNew) {
            [dataManager updateHost:committedHost];
            callback(committedHost, nil);
        } else {
            [dataManager updateExistingHost:committedHost];
            callback(nil, @"Host information updated");
        }
    } else if (!prohibitedAddress) {
        callback(nil, @"Could not connect to host.\n\nIf you're hosting using GeForce Experience, make sure you've enabled the toggle on the SHIELD tab.\n\nIf you're hosting using Sunshine, ensure it is running properly. If you're using a non-default port, you will need to include that here.");
    } else {
        callback(nil, prohibitedAddressMessage);
    }
}

- (void) resetDiscoveryState {
    // Allow us to rediscover hosts that were already found before
    [_mdnsMan forgetHosts];
}

- (void) startDiscovery {
    @synchronized (_hostQueue) {
        if (shouldDiscover) {
            return;
        }
        
        Log(LOG_I, @"Starting discovery");
        shouldDiscover = YES;
        [_mdnsMan searchForHosts];
        
        for (TemporaryHost* host in _hostQueue) {
            if (![_pausedHosts containsObject:host]) {
                [_opQueue addOperation:[self createWorkerForHost:host]];
            }
        }
    }
}

- (void) stopDiscovery {
    @synchronized (_hostQueue) {
        if (!shouldDiscover) {
            return;
        }
        
        Log(LOG_I, @"Stopping discovery");
        shouldDiscover = NO;
        [_mdnsMan stopSearching];
        [_opQueue cancelAllOperations];
    }
}

- (void) stopDiscoveryBlocking {
    Log(LOG_I, @"Stopping discovery and waiting for workers to stop");
    
    @synchronized (_hostQueue) {
        if (shouldDiscover) {
            shouldDiscover = NO;
            [_mdnsMan stopSearching];
            [_opQueue cancelAllOperations];
        }
    }
    
    // Ensure we always wait, just in case discovery
    // was stopped already but in an async manner that
    // left operations in progress.
    [_opQueue waitUntilAllOperationsAreFinished];
    
    Log(LOG_I, @"All discovery workers stopped");
}

- (BOOL) commitDiscoveredHost:(TemporaryHost*)host
                      address:(NSString*)address
            verifiedHttpsPort:(unsigned short)verifiedHttpsPort
             verifiedServerId:(NSString*)verifiedServerId
                  isCaTrusted:(BOOL)isCaTrusted
                  initialCert:(NSData*)initialCert
         needsHttpsServerInfo:(BOOL)needsHttpsServerInfo
                     fastFail:(BOOL)fastFail
             committedHostOut:(TemporaryHost**)committedHostOut
                  addedNewOut:(BOOL*)addedNewOut {
    NSData* currentInitialCert = initialCert;
    BOOL currentNeedsHttps = needsHttpsServerInfo;
    
    while (true) {
        NSData* certToVerify = nil;
        @synchronized (_hostQueue) {
            TemporaryHost* target = [self findHostByServerIdLocked:verifiedServerId];
            if (target == nil && host.legacyUniqueId.length > 0) {
                target = [self findMatchingLegacyHostLocked:host.legacyUniqueId
                                                    address:address
                                                  httpsPort:verifiedHttpsPort
                                           verifiedServerId:verifiedServerId];
            }
            
            if (target != nil) {
                @synchronized (target) {
                    if (!isCaTrusted && target.serverCert != nil &&
                        (currentInitialCert == nil || ![target.serverCert isEqualToData:currentInitialCert])) {
                        // Host acquired or updated a pinned cert after our initial check;
                        // verify over HTTPS before merging so we don't overwrite pairState.
                        certToVerify = target.serverCert;
                    } else {
                        if (host.address != nil) {
                            target.address = host.address;
                        }
                        if (host.localAddress != nil) {
                            target.localAddress = host.localAddress;
                        }
                        if (host.ipv6Address != nil) {
                            target.ipv6Address = host.ipv6Address;
                        }
                        if (host.externalAddress != nil) {
                            target.externalAddress = host.externalAddress;
                        }
                        if (host.httpsPort != 0) {
                            target.httpsPort = host.httpsPort;
                        }
                        target.isNvidiaServerSoftware = host.isNvidiaServerSoftware;
                        if (target.serverId.length == 0) {
                            target.serverId = verifiedServerId;
                            if (isCaTrusted) {
                                target.serverCert = nil;
                            }
                            Log(LOG_I, @"Migrated host %@ to server ID %@", target.name, verifiedServerId);
                        }
                        if (currentNeedsHttps) {
                            target.pairState = host.pairState;
                        }
                        if (!isCaTrusted && host.serverCert != nil && currentInitialCert != nil &&
                            [currentInitialCert isEqualToData:target.serverCert] &&
                            ![host.serverCert isEqualToData:target.serverCert]) {
                            target.serverCert = host.serverCert;
                        }
                        target.activeAddress = host.activeAddress;
                        target.state = host.state;
                        if (committedHostOut != NULL) {
                            *committedHostOut = target;
                        }
                        if (addedNewOut != NULL) {
                            *addedNewOut = NO;
                        }
                        return YES;
                    }
                }
            } else {
                if (host.uuid.length == 0) {
                    host.uuid = verifiedServerId;
                }
                [_hostQueue addObject:host];
                if (shouldDiscover) {
                    [_opQueue addOperation:[self createWorkerForHost:host]];
                }
                if (committedHostOut != NULL) {
                    *committedHostOut = host;
                }
                if (addedNewOut != NULL) {
                    *addedNewOut = YES;
                }
                return YES;
            }
        }
        
        if (certToVerify != nil) {
            HttpManager* httpsMan = [[HttpManager alloc] initWithAddress:address
                                                               httpsPort:verifiedHttpsPort
                                                              serverCert:certToVerify
                                                              useTrueUid:!host.isNvidiaServerSoftware
                                                             preferHttps:NO];
            ServerInfoResponse* httpsResp = [[ServerInfoResponse alloc] init];
            [httpsMan executeRequestSynchronously:[HttpRequest requestForResponse:httpsResp
                                                                   withUrlRequest:[httpsMan newServerInfoRequest:fastFail]
                                                                    fallbackError:401
                                                                  fallbackRequest:[httpsMan newHttpServerInfoRequest:fastFail]]];
            if (![httpsResp isStatusOk]) {
                Log(LOG_W, @"Failed concurrent HTTPS serverinfo verification for %@: %@", address, httpsResp.statusMessage);
                return NO;
            }
            NSString* httpsLegacyUniqueId = [[httpsResp getStringTag:TAG_UNIQUE_ID] trim];
            if (host.legacyUniqueId.length > 0 && ![httpsLegacyUniqueId isEqualToString:host.legacyUniqueId]) {
                Log(LOG_W, @"Concurrent HTTPS serverinfo uniqueid mismatch for %@: %@ != %@", address, httpsLegacyUniqueId, host.legacyUniqueId);
                return NO;
            }
            [httpsResp populateHost:host];
            currentInitialCert = certToVerify;
            host.serverCert = [httpsMan serverCert] ?: certToVerify;
            currentNeedsHttps = YES;
        }
    }
}

- (BOOL) commitPolledHost:(TemporaryHost*)host
                  address:(NSString*)address
                 response:(id)response
        verifiedHttpsPort:(unsigned short)verifiedHttpsPort
         snapshotServerId:(NSString*)snapshotServerId
       snapshotServerCert:(NSData*)snapshotServerCert
         migratedServerId:(NSString*)migratedServerId
        renewedServerCert:(NSData*)renewedServerCert {
    ServerInfoResponse* serverInfoResp = (ServerInfoResponse*)response;
    @synchronized (_hostQueue) {
        if (![_hostQueue containsObject:host]) {
            return NO;
        }
        
        if (migratedServerId.length > 0) {
            TemporaryHost* owner = [self findHostByServerIdLocked:migratedServerId];
            if (owner != nil && owner != host) {
                Log(LOG_W, @"Refusing to migrate %@ to server ID already owned by %@", host.name, owner.name);
                return NO;
            }
            
            @synchronized (host) {
                if (host.serverId.length > 0 && ![host.serverId isEqualToString:migratedServerId]) {
                    Log(LOG_W, @"Host %@ was already migrated to a different server ID %@ (expected %@)",
                        host.name, host.serverId, migratedServerId);
                    return NO;
                }
                
                BOOL certChanged = !((host.serverCert == nil && snapshotServerCert == nil) ||
                                     [host.serverCert isEqualToData:snapshotServerCert]);
                if (host.serverId.length == 0 && certChanged &&
                    ![CryptoManager legacyPairedDerCert:host.serverCert
                                        matchesIdentity:migratedServerId
                                             forAddress:address
                                              httpsPort:verifiedHttpsPort]) {
                    Log(LOG_W, @"Saved legacy certificate for %@ changed and no longer matches verified identity at %@",
                        host.name, address);
                    return NO;
                }
                
                BOOL wasUnmigrated = (host.serverId.length == 0);
                host.serverId = migratedServerId;
                if ([TemporaryHost isCaTrustedServerId:migratedServerId]) {
                    host.serverCert = nil;
                }
                if (wasUnmigrated) {
                    Log(LOG_I, @"Migrated host %@ to server ID %@", host.name, migratedServerId);
                }
                host.activeAddress = address;
                [serverInfoResp populateHost:host];
                host.state = StateOnline;
                return YES;
            }
        }
        
        @synchronized (host) {
            if (host.serverId.length == 0 || ![host.serverId isEqualToString:snapshotServerId]) {
                return NO;
            }
            
            BOOL isCaTrusted = [TemporaryHost isCaTrustedServerId:snapshotServerId];
            if (!isCaTrusted && snapshotServerCert == nil && host.serverCert != nil) {
                // Host was paired concurrently during this unpaired HTTP poll;
                // refuse to overwrite pairState with stale HTTP-only state.
                return NO;
            }
            
            if (!isCaTrusted && renewedServerCert != nil && snapshotServerCert != nil &&
                [snapshotServerCert isEqualToData:host.serverCert]) {
                host.serverCert = renewedServerCert;
            }
            
            host.activeAddress = address;
            [serverInfoResp populateHost:host];
            host.state = StateOnline;
            return YES;
        }
    }
}

- (BOOL) addHostToDiscovery:(TemporaryHost *)host {
    if (host.uuid.length == 0 && host.serverId.length == 0) {
        return NO;
    }
    if (host.uuid.length == 0) {
        host.uuid = host.serverId;
    }
    
    @synchronized (_hostQueue) {
        TemporaryHost *existingHost = nil;
        if (host.serverId.length > 0) {
            existingHost = [self findHostByServerIdLocked:host.serverId];
            if (existingHost == nil && host.legacyUniqueId.length > 0) {
                existingHost = [self findMatchingLegacyHostLocked:host.legacyUniqueId
                                                          address:host.activeAddress
                                                        httpsPort:host.httpsPort
                                                 verifiedServerId:host.serverId];
            }
        } else {
            existingHost = [self getHostInDiscoveryLocked:host.uuid];
        }
        
        if (existingHost != nil) {
            @synchronized (existingHost) {
                // Update address of existing host
                if (host.address != nil) {
                    existingHost.address = host.address;
                }
                if (host.localAddress != nil) {
                    existingHost.localAddress = host.localAddress;
                }
                if (host.ipv6Address != nil) {
                    existingHost.ipv6Address = host.ipv6Address;
                }
                if (host.externalAddress != nil) {
                    existingHost.externalAddress = host.externalAddress;
                }
                if (host.httpsPort != 0) {
                    existingHost.httpsPort = host.httpsPort;
                }
                if (existingHost.serverId.length == 0 && host.serverId.length > 0) {
                    existingHost.serverId = host.serverId;
                    if ([TemporaryHost isCaTrustedServerId:host.serverId]) {
                        existingHost.serverCert = nil;
                    }
                    Log(LOG_I, @"Migrated host %@ to server ID %@", existingHost.name, host.serverId);
                }
                existingHost.activeAddress = host.activeAddress;
                existingHost.state = host.state;
            }
            return NO;
        }
        else {
            [_hostQueue addObject:host];
            if (shouldDiscover) {
                [_opQueue addOperation:[self createWorkerForHost:host]];
            }
            return YES;
        }
    }
}

- (void) removeHostFromDiscovery:(TemporaryHost *)host {
    @synchronized (_hostQueue) {
        for (DiscoveryWorker* worker in [_opQueue operations]) {
            if ([worker getHost] == host) {
                [worker cancel];
            }
        }
        
        [_hostQueue removeObject:host];
        [_pausedHosts removeObject:host];
    }
}

- (void) pauseDiscoveryForHost:(TemporaryHost *)host {
    @synchronized (_hostQueue) {
        // Stop any worker for the host
        for (DiscoveryWorker* worker in [_opQueue operations]) {
            if ([worker getHost] == host) {
                [worker cancel];
            }
        }
        
        // Add it to the paused hosts list
        [_pausedHosts addObject:host];
    }
}

- (void) resumeDiscoveryForHost:(TemporaryHost *)host {
    @synchronized (_hostQueue) {
        // Remove it from the paused hosts list
        [_pausedHosts removeObject:host];
        
        // Start discovery again
        if (shouldDiscover) {
            [_opQueue addOperation:[self createWorkerForHost:host]];
        }
    }
}

// Override from MDNSCallback - called in a worker thread
- (void)updateHost:(TemporaryHost*)host {
    // Discover the hosts before adding to eliminate duplicates
    Log(LOG_D, @"Found host through MDNS: %@:", host.name);
    
    NSMutableArray* candidateAddresses = [[NSMutableArray alloc] init];
    if (host.localAddress.length > 0) {
        [candidateAddresses addObject:host.localAddress];
    }
    if (host.ipv6Address.length > 0 && ![candidateAddresses containsObject:host.ipv6Address]) {
        [candidateAddresses addObject:host.ipv6Address];
    }
    
    BOOL discovered = NO;
    BOOL needsHttpsServerInfo = NO;
    BOOL isCaTrusted = NO;
    unsigned short verifiedHttpsPort = 0;
    NSString* verifiedAddress = nil;
    NSString* verifiedServerId = nil;
    NSData* existingCert = nil;
    for (NSString* address in candidateAddresses) {
        HttpManager* hMan = [[HttpManager alloc] initWithAddress:address httpsPort:0 serverCert:nil];
        ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp
                                                           withUrlRequest:[hMan newHttpServerInfoRequest:true]]];
        if (![serverInfoResp isStatusOk]) {
            continue;
        }
        
        NSInteger parsedPort = 0;
        unsigned short httpsPort = ([serverInfoResp getIntTag:TAG_HTTPS_PORT value:&parsedPort] && parsedPort > 0)
            ? (unsigned short)parsedPort
            : 47984;
        
        int idStatus = LI_SID_FAILED;
        NSString* candidateServerId = [CryptoManager fetchVerifiedServerIdentityForAddress:address
                                                                                 httpsPort:httpsPort
                                                                                 timeoutMs:IDENTITY_ADD_TIMEOUT_MS
                                                                                    status:&idStatus];
        if (candidateServerId.length == 0) {
            Log(LOG_W, @"Failed to verify mDNS server identity for %@ HTTPS port %u (status=%d)",
                address, httpsPort, idStatus);
            continue;
        }
        
        host.activeAddress = address;
        host.state = StateOnline;
        host.uuid = candidateServerId;
        host.serverId = candidateServerId;
        [serverInfoResp populateHost:host];
        NSString* httpLegacyUniqueId = host.legacyUniqueId;
        
        TemporaryHost* existingHost = [self findHostByServerId:candidateServerId];
        if (existingHost == nil) {
            existingHost = [self findMatchingLegacyHost:httpLegacyUniqueId
                                                address:address
                                              httpsPort:httpsPort
                                       verifiedServerId:candidateServerId];
        }
        
        isCaTrusted = [TemporaryHost isCaTrustedServerId:candidateServerId];
        existingCert = nil;
        if (existingHost != nil && !isCaTrusted) {
            @synchronized (existingHost) {
                existingCert = existingHost.serverCert;
            }
        }
        needsHttpsServerInfo = isCaTrusted || existingCert != nil;
        if (needsHttpsServerInfo) {
            HttpManager* httpsMan = [[HttpManager alloc] initWithAddress:address
                                                               httpsPort:httpsPort
                                                              serverCert:(isCaTrusted ? nil : existingCert)
                                                              useTrueUid:!host.isNvidiaServerSoftware
                                                             preferHttps:isCaTrusted];
            ServerInfoResponse* httpsResp = [[ServerInfoResponse alloc] init];
            [httpsMan executeRequestSynchronously:[HttpRequest requestForResponse:httpsResp
                                                                   withUrlRequest:[httpsMan newServerInfoRequest:true]
                                                                    fallbackError:401
                                                                  fallbackRequest:[httpsMan newHttpServerInfoRequest:true]]];
            if (![httpsResp isStatusOk]) {
                Log(LOG_W, @"Failed HTTPS serverinfo verification for mDNS host %@: %@", address, httpsResp.statusMessage);
                continue;
            }
            NSString* httpsLegacyUniqueId = [[httpsResp getStringTag:TAG_UNIQUE_ID] trim];
            if (httpLegacyUniqueId.length > 0 && ![httpsLegacyUniqueId isEqualToString:httpLegacyUniqueId]) {
                Log(LOG_W, @"HTTPS serverinfo uniqueid mismatch for mDNS host %@: %@ != %@", address, httpsLegacyUniqueId, httpLegacyUniqueId);
                continue;
            }
            if (isCaTrusted) {
                NSInteger parsedHttpsPort = 0;
                unsigned short httpsRespPort = ([httpsResp getIntTag:TAG_HTTPS_PORT value:&parsedHttpsPort] && parsedHttpsPort > 0)
                    ? (unsigned short)parsedHttpsPort
                    : 47984;
                if (httpsRespPort != httpsPort) {
                    Log(LOG_W, @"HTTPS serverinfo reported unexpected HttpsPort %u for CA-trusted mDNS host %@ (expected %u)",
                        httpsRespPort, address, httpsPort);
                    continue;
                }
            }
            [httpsResp populateHost:host];
            if (!isCaTrusted && [httpsMan serverCert] != nil && ![existingCert isEqualToData:[httpsMan serverCert]]) {
                host.serverCert = [httpsMan serverCert];
            }
        }
        
        verifiedHttpsPort = httpsPort;
        verifiedAddress = address;
        verifiedServerId = candidateServerId;
        discovered = YES;
        break;
    }
    
    if (!discovered) {
        return;
    }
    
    TemporaryHost* committedHost = nil;
    BOOL addedNew = NO;
    if (![self commitDiscoveredHost:host
                            address:verifiedAddress
                  verifiedHttpsPort:verifiedHttpsPort
                   verifiedServerId:verifiedServerId
                        isCaTrusted:isCaTrusted
                        initialCert:existingCert
               needsHttpsServerInfo:needsHttpsServerInfo
                           fastFail:YES
                   committedHostOut:&committedHost
                        addedNewOut:&addedNew]) {
        return;
    }
    
    DataManager* dataManager = [[DataManager alloc] init];
    if (addedNew) {
        Log(LOG_I, @"Found new host through MDNS: %@:", committedHost.name);
        [dataManager updateHost:committedHost];
        NSArray* hostsSnapshot = nil;
        @synchronized (_hostQueue) {
            hostsSnapshot = [NSArray arrayWithArray:_hostQueue];
        }
        [_callback updateAllHosts:hostsSnapshot];
    } else {
        [dataManager updateExistingHost:committedHost];
        Log(LOG_D, @"Found existing host through MDNS: %@", committedHost.name);
    }
}

// Caller must hold @synchronized (_hostQueue)
- (TemporaryHost*) findHostByServerIdLocked:(NSString*)serverId {
    if (serverId.length == 0) {
        return nil;
    }
    
    for (TemporaryHost* discoveredHost in _hostQueue) {
        @synchronized (discoveredHost) {
            if (discoveredHost.serverId.length > 0 && [discoveredHost.serverId isEqualToString:serverId]) {
                return discoveredHost;
            }
        }
    }
    return nil;
}

- (TemporaryHost*) findHostByServerId:(NSString*)serverId {
    @synchronized (_hostQueue) {
        return [self findHostByServerIdLocked:serverId];
    }
}

// Caller must hold @synchronized (_hostQueue)
- (TemporaryHost*) findMatchingLegacyHostLocked:(NSString*)legacyUniqueId
                                        address:(NSString*)address
                                      httpsPort:(unsigned short)httpsPort
                               verifiedServerId:(NSString*)verifiedServerId {
    if (legacyUniqueId.length == 0 || verifiedServerId.length == 0) {
        return nil;
    }
    
    for (TemporaryHost* discoveredHost in _hostQueue) {
        NSData* savedCert = nil;
        BOOL isLegacyMatch = NO;
        @synchronized (discoveredHost) {
            if (discoveredHost.serverId.length == 0 &&
                discoveredHost.uuid.length > 0 &&
                [discoveredHost.uuid isEqualToString:legacyUniqueId]) {
                savedCert = discoveredHost.serverCert;
                isLegacyMatch = YES;
            }
        }
        if (isLegacyMatch &&
            [CryptoManager legacyPairedDerCert:savedCert
                               matchesIdentity:verifiedServerId
                                    forAddress:address
                                     httpsPort:httpsPort]) {
            return discoveredHost;
        }
    }
    return nil;
}

- (TemporaryHost*) findMatchingLegacyHost:(NSString*)legacyUniqueId
                                  address:(NSString*)address
                                httpsPort:(unsigned short)httpsPort
                         verifiedServerId:(NSString*)verifiedServerId {
    if (legacyUniqueId.length == 0 || verifiedServerId.length == 0) {
        return nil;
    }
    
    TemporaryHost* candidate = nil;
    NSData* savedCert = nil;
    @synchronized (_hostQueue) {
        for (TemporaryHost* discoveredHost in _hostQueue) {
            @synchronized (discoveredHost) {
                if (discoveredHost.serverId.length == 0 &&
                    discoveredHost.uuid.length > 0 &&
                    [discoveredHost.uuid isEqualToString:legacyUniqueId]) {
                    candidate = discoveredHost;
                    savedCert = discoveredHost.serverCert;
                    break;
                }
            }
        }
    }
    if (candidate == nil) {
        return nil;
    }
    
    if (![CryptoManager legacyPairedDerCert:savedCert
                            matchesIdentity:verifiedServerId
                                 forAddress:address
                                  httpsPort:httpsPort]) {
        return nil;
    }
    
    return candidate;
}

// Caller must hold @synchronized (_hostQueue)
- (TemporaryHost*) getHostInDiscoveryLocked:(NSString*)uuidString {
    if (uuidString.length == 0) {
        return nil;
    }
    
    for (TemporaryHost* discoveredHost in _hostQueue) {
        if (discoveredHost.uuid.length > 0 && [discoveredHost.uuid isEqualToString:uuidString]) {
            return discoveredHost;
        }
    }
    return nil;
}

- (TemporaryHost*) getHostInDiscovery:(NSString*)uuidString {
    @synchronized (_hostQueue) {
        return [self getHostInDiscoveryLocked:uuidString];
    }
}

- (NSOperation*) createWorkerForHost:(TemporaryHost*)host {
    DiscoveryWorker* worker = [[DiscoveryWorker alloc] initWithHost:host discoveryManager:self];
    return worker;
}

@end
