//
//  DiscoveryManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/1/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "MDNSManager.h"
#import "TemporaryHost.h"

@protocol DiscoveryCallback <NSObject>

- (void) updateAllHosts:(NSArray*)hosts;

@end

@interface DiscoveryManager : NSObject <MDNSCallback>

- (id) initWithHosts:(NSArray*)hosts andCallback:(id<DiscoveryCallback>) callback;
- (void) startDiscovery;
- (void) stopDiscovery;
- (void) stopDiscoveryBlocking;
- (void) resetDiscoveryState;
- (BOOL) addHostToDiscovery:(TemporaryHost*)host;
- (void) removeHostFromDiscovery:(TemporaryHost*)host;
- (void) pauseDiscoveryForHost:(TemporaryHost *)host;
- (void) resumeDiscoveryForHost:(TemporaryHost *)host;
- (void) discoverHost:(NSString*)hostAddress withCallback:(void (^)(TemporaryHost*, NSString*))callback;
- (TemporaryHost*) findHostByServerId:(NSString*)serverId;
- (TemporaryHost*) findMatchingLegacyHost:(NSString*)legacyUniqueId
                                  address:(NSString*)address
                                httpsPort:(unsigned short)httpsPort
                         verifiedServerId:(NSString*)verifiedServerId;
- (BOOL) commitPolledHost:(TemporaryHost*)host
                  address:(NSString*)address
                 response:(id)response
        verifiedHttpsPort:(unsigned short)verifiedHttpsPort
         snapshotServerId:(NSString*)snapshotServerId
       snapshotServerCert:(NSData*)snapshotServerCert
         migratedServerId:(NSString*)migratedServerId
        renewedServerCert:(NSData*)renewedServerCert;

@end
