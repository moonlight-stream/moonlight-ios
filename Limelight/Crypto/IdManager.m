//
//  IdManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/31/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "IdManager.h"
#import "DataManager.h"

@implementation IdManager

+ (NSString*) getUniqueId {
    static NSString* uniqueId = nil;
    static dispatch_once_t pred;
    dispatch_once(&pred, ^{
        DataManager* dataMan = [[DataManager alloc] init];

        uniqueId = [dataMan getUniqueId];
        if (uniqueId == nil) {
            uniqueId = [IdManager generateUniqueId];
            [dataMan updateUniqueId:uniqueId];
            Log(LOG_I, @"No UUID found. Generated new UUID: %@", uniqueId);
        }
    });
    
    return uniqueId;
}

+ (NSString*) generateUniqueId {
    UInt64 uuidLong = ((UInt64) arc4random() << 32) | arc4random();
    return [NSString stringWithFormat:@"%016llx", uuidLong];
}

@end
