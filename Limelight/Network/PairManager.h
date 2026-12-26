//
//  PairManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpManager.h"
#import "TemporaryHost.h"

@protocol PairCallback <NSObject>

- (void) startPairing:(NSString*)PIN;
- (void) pairSuccessful:(NSData*)serverCert forHost:(TemporaryHost*)host;
- (void) pairFailed:(NSString*)message;
- (void) alreadyPairedForHost:(TemporaryHost*)host;

@end

@interface PairManager : NSOperation
- (id) initWithManager:(HttpManager*)httpManager host:(TemporaryHost*)host clientCert:(NSData*)clientCert callback:(id<PairCallback>)callback;
@end
