//
//  KeychainManager.h
//  Moonlight
//
//  Created by Moonlight Stream on 12/15/26.
//  Copyright © 2026 Moonlight Stream. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <Security/Security.h>

@interface KeychainManager : NSObject

+ (NSString*) readUniqueId:(OSStatus*)outStatus;
+ (BOOL) writeUniqueId:(NSString*)uniqueId;

@end
