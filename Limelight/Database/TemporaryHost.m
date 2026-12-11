//
//  TemporaryHost.m
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "DataManager.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"

#include "Limelight.h"

@implementation TemporaryHost

+ (BOOL) isCaTrustedServerId:(NSString*)serverId {
    return serverId != nil && [serverId hasPrefix:@LI_SID_PREFIX_CA];
}

- (BOOL) isCaTrustedIdentity {
    return [TemporaryHost isCaTrustedServerId:self.serverId];
}

- (id) init {
    self = [super init];
    self.appList = [[NSMutableSet alloc] init];
    self.currentGame = @"0";
    self.state = StateUnknown;
    self.isNvidiaServerSoftware = YES;
    
    return self;
}

- (id) initFromHost:(Host*)host {
    self = [self init];
    
    self.address = host.address;
    self.externalAddress = host.externalAddress;
    self.localAddress = host.localAddress;
    self.ipv6Address = host.ipv6Address;
    self.mac = host.mac;
    self.name = host.name;
    self.uuid = host.uuid;
    self.serverId = host.serverId;
    self.serverCodecModeSupport = host.serverCodecModeSupport;
    self.serverCert = [self isCaTrustedIdentity] ? nil : host.serverCert;
    self.isNvidiaServerSoftware = host.isNvidiaServerSoftware;
    
    // Older clients stored a non-URL-escaped IPv6 string. Try to detect that and fix it up.
    if (self.ipv6Address != nil && ![self.ipv6Address containsString:@"["]) {
        self.ipv6Address = [Utils addressAndPortToAddressPortString:self.ipv6Address port:47989];
    }
    
    // Ensure we don't use a stale cached pair state if we haven't pinned the cert yet
    // (CA-trusted hosts intentionally have serverCert == nil).
    self.pairState = (self.serverCert != nil || [self isCaTrustedIdentity]) ? [host.pairState intValue] : PairStateUnpaired;
    
    NSMutableSet *appList = [[NSMutableSet alloc] init];

    for (App* app in host.appList) {
        TemporaryApp *tempApp = [[TemporaryApp alloc] initFromApp:app withTempHost:self];
        [appList addObject:tempApp];
    }
    
    self.appList = appList;
    
    return self;
}

- (void) propagateChangesToParent:(Host*)parentHost {
    @synchronized (self) {
        // Avoid overwriting existing data with nil if
        // we don't have everything populated in the temporary
        // host.
        if (self.address != nil) {
            parentHost.address = self.address;
        }
        if (self.externalAddress != nil) {
            parentHost.externalAddress = self.externalAddress;
        }
        if (self.localAddress != nil) {
            parentHost.localAddress = self.localAddress;
        }
        if (self.ipv6Address != nil) {
            parentHost.ipv6Address = self.ipv6Address;
        }
        if (self.mac != nil) {
            parentHost.mac = self.mac;
        }
        if (self.serverId.length > 0) {
            parentHost.serverId = self.serverId;
        }
        if ([self isCaTrustedIdentity]) {
            parentHost.serverCert = nil;
        } else if (self.serverCert != nil) {
            parentHost.serverCert = self.serverCert;
        }
        parentHost.name = self.name;
        parentHost.uuid = self.uuid;
        parentHost.serverCodecModeSupport = self.serverCodecModeSupport;
        parentHost.pairState = [NSNumber numberWithInt:self.pairState];
        parentHost.isNvidiaServerSoftware = self.isNvidiaServerSoftware;
    }
}

- (NSComparisonResult)compareName:(TemporaryHost *)other {
    return [self.name caseInsensitiveCompare:other.name];
}

- (NSUInteger)hash {
    return [self.uuid hash];
}

- (BOOL)isEqual:(id)object {
    if (self == object) {
        return YES;
    }
    
    if (![object isKindOfClass:[self class]]) {
        return NO;
    }
    
    return [self.uuid isEqualToString:((Host*)object).uuid];
}

@end
