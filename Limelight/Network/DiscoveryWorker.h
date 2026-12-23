//
//  DiscoveryWorker.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "TemporaryHost.h"

@class DiscoveryManager;

@interface DiscoveryWorker : NSOperation

- (id) initWithHost:(TemporaryHost*)host;
- (id) initWithHost:(TemporaryHost*)host discoveryManager:(DiscoveryManager*)discoveryManager;
- (void) discoverHost;
- (TemporaryHost*) getHost;

@end
