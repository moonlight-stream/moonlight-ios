//
//  Utils.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@interface Utils : NSObject

typedef NS_ENUM(int, PairState) {
    PairStateUnknown,
    PairStateUnpaired,
    PairStatePaired
};

typedef NS_ENUM(int, State) {
    StateUnknown,
    StateOffline,
    StateOnline
};

typedef NS_ENUM(int32_t, VideoScalingMode) {
    VIDEO_SCALING_MODE_FIT = 0,
    VIDEO_SCALING_MODE_FILL = 1,
    VIDEO_SCALING_MODE_STRETCH = 2,
};

FOUNDATION_EXPORT NSString *const deviceName;

+ (NSData*) randomBytes:(NSInteger)length;
+ (NSString*) bytesToHex:(NSData*)data;
+ (NSData*) hexToBytes:(NSString*) hex;
+ (void) addHelpOptionToDialog:(UIAlertController*)dialog;
+ (BOOL) isActiveNetworkVPN;
+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port;
+ (NSString*) addressPortStringToAddress:(NSString*)addressPort;
+ (unsigned short) addressPortStringToPort:(NSString*)addressPort;
+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port;
+ (CGRect) videoRectForBounds:(CGRect)bounds streamAspectRatio:(float)aspectRatio scalingMode:(VideoScalingMode)scalingMode;

#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString;
+ (CGSize) makeEvenResolution:(CGSize)resolution;
+ (CGSize) displayResolutionForWindow:(UIWindow*)window safeArea:(BOOL)safeArea;
+ (CGSize) legacyDisplayResolutionForWindow:(UIWindow*)window safeArea:(BOOL)safeArea;
#endif

@end

@interface NSString (NSStringWithTrim)

- (NSString*) trim;

@end
