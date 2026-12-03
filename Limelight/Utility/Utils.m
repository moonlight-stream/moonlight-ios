//
//  Utils.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "Utils.h"
#import "AppDelegate.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <netdb.h>

@implementation Utils
NSString *const deviceName = @"roth";

+ (NSData*) randomBytes:(NSInteger)length {
    char* bytes = malloc(length);
    arc4random_buf(bytes, length);
    NSData* randomData = [NSData dataWithBytes:bytes length:length];
    free(bytes);
    return randomData;
}

+ (NSData*) hexToBytes:(NSString*) hex {
    unsigned long len = [hex length];
    NSMutableData* data = [NSMutableData dataWithCapacity:len / 2];
    char byteChars[3] = {'\0','\0','\0'};
    unsigned long wholeByte;
    
    const char *chars = [hex UTF8String];
    int i = 0;
    while (i < len) {
        byteChars[0] = chars[i++];
        byteChars[1] = chars[i++];
        wholeByte = strtoul(byteChars, NULL, 16);
        [data appendBytes:&wholeByte length:1];
    }
    
    return data;
}

+ (NSString*) bytesToHex:(NSData*)data {
    const unsigned char* bytes = [data bytes];
    NSMutableString *hex = [[NSMutableString alloc] init];
    for (int i = 0; i < [data length]; i++) {
        [hex appendFormat:@"%02X" , bytes[i]];
    }
    return hex;
}

+ (BOOL)isActiveNetworkVPN {
    NSDictionary *dict = CFBridgingRelease(CFNetworkCopySystemProxySettings());
    NSArray *keys = [dict[@"__SCOPED__"] allKeys];
    for (NSString *key in keys) {
        if ([key containsString:@"tap"] ||
            [key containsString:@"tun"] ||
            [key containsString:@"ppp"] ||
            [key containsString:@"ipsec"]) {
            return YES;
        }
    }
    return NO;
}

#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:urlString] options:@{} completionHandler:nil];
}

+ (CGSize) makeEvenResolution:(CGSize)resolution {
    NSInteger width = MAX(256L, lround(resolution.width) & ~1L);
    NSInteger height = MAX(256L, lround(resolution.height) & ~1L);
    return CGSizeMake(width, height);
}

+ (CGSize) rawDisplayResolutionForWindow:(UIWindow*)window safeArea:(BOOL)safeArea useNativeScale:(BOOL)useNativeScale {
    if (window == nil) {
        window = ((AppDelegate *)[UIApplication sharedApplication].delegate).window;
    }

    UIScreen *screen = window.screen ?: [UIScreen mainScreen];
    CGFloat scale = (useNativeScale && screen.nativeScale > 0) ? screen.nativeScale : screen.scale;
    CGRect bounds = window != nil ? window.bounds : screen.bounds;
    UIEdgeInsets safeInsets = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        if (window != nil) {
            safeInsets = window.safeAreaInsets;
        }
    }

    CGFloat widthPoints;
    CGFloat heightPoints;
    if (bounds.size.width >= bounds.size.height) {
        widthPoints = safeArea ? MAX(1.0, bounds.size.width - safeInsets.left - safeInsets.right) : bounds.size.width;
        heightPoints = bounds.size.height;
    }
    else {
        widthPoints = safeArea ? MAX(1.0, bounds.size.height - safeInsets.top - safeInsets.bottom) : bounds.size.height;
        heightPoints = bounds.size.width;
    }

    return CGSizeMake(widthPoints * scale, heightPoints * scale);
}

+ (CGSize) displayResolutionForWindow:(UIWindow*)window safeArea:(BOOL)safeArea {
    CGSize raw = [self rawDisplayResolutionForWindow:window safeArea:safeArea useNativeScale:YES];
    return [self makeEvenResolution:raw];
}

+ (CGSize) legacyDisplayResolutionForWindow:(UIWindow*)window safeArea:(BOOL)safeArea {
    return [self rawDisplayResolutionForWindow:window safeArea:safeArea useNativeScale:NO];
}
#endif

+ (void) addHelpOptionToDialog:(UIAlertController*)dialog {
#if !TARGET_OS_TV
    // tvOS doesn't have a browser
    [dialog addAction:[UIAlertAction actionWithTitle:@"Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
    }]];
#endif
}

+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port {
    if (![addressPort containsString:@":"]) {
        // If there's no port or IPv6 separator, the whole thing is an address
        *address = NSMakeRange(0, [addressPort length]);
        *port = NSMakeRange(NSNotFound, 0);
        return TRUE;
    }
    
    NSInteger locationOfOpeningBracket = [addressPort rangeOfString:@"["].location;
    NSInteger locationOfClosingBracket = [addressPort rangeOfString:@"]"].location;
    if (locationOfOpeningBracket != NSNotFound || locationOfClosingBracket != NSNotFound) {
        // If we have brackets, it's an IPv6 address
        if (locationOfOpeningBracket == NSNotFound || locationOfClosingBracket == NSNotFound ||
            locationOfClosingBracket < locationOfOpeningBracket) {
            // Invalid address format
            return FALSE;
        }
        
        // Cut at the brackets
        *address = NSMakeRange(locationOfOpeningBracket + 1, locationOfClosingBracket - locationOfOpeningBracket - 1);
    }
    else {
        // It's an IPv4 address, so just cut at the port separator
        *address = NSMakeRange(0, [addressPort rangeOfString:@":"].location);
    }
    
    NSUInteger remainingStringLocation = address->location + address->length;
    NSRange remainingStringRange = NSMakeRange(remainingStringLocation, [addressPort length] - remainingStringLocation);
    NSInteger locationOfPortSeparator = [addressPort rangeOfString:@":" options:0 range:remainingStringRange].location;
    if (locationOfPortSeparator != NSNotFound) {
        *port = NSMakeRange(locationOfPortSeparator + 1, [addressPort length] - locationOfPortSeparator - 1);
    }
    else {
        *port = NSMakeRange(NSNotFound, 0);
    }
    
    return TRUE;
}

+ (NSString*) addressPortStringToAddress:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange]) {
        return nil;
    }
    
    return [addressPort substringWithRange:addressRange];
}

+ (unsigned short) addressPortStringToPort:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange] || portRange.location == NSNotFound) {
        return 47989;
    }
    
    return [[addressPort substringWithRange:portRange] integerValue];
}

+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port {
    if ([address containsString:@":"]) {
        // IPv6 addresses require escaping
        return [NSString stringWithFormat:@"[%@]:%u", address, port];
    }
    else {
        return [NSString stringWithFormat:@"%@:%u", address, port];
    }
}

+ (CGRect) videoRectForBounds:(CGRect)bounds streamAspectRatio:(float)aspectRatio scalingMode:(VideoScalingMode)scalingMode {
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    if (width <= 0 || height <= 0 || aspectRatio <= 0) {
        return bounds;
    }

    CGSize videoSize;
    switch (scalingMode) {
        case VIDEO_SCALING_MODE_FILL:
            if (width > height * aspectRatio) {
                videoSize = CGSizeMake(width, width / aspectRatio);
            }
            else {
                videoSize = CGSizeMake(height * aspectRatio, height);
            }
            break;

        case VIDEO_SCALING_MODE_STRETCH:
            videoSize = CGSizeMake(width, height);
            break;

        case VIDEO_SCALING_MODE_FIT:
        default:
            if (width > height * aspectRatio) {
                videoSize = CGSizeMake(height * aspectRatio, height);
            }
            else {
                videoSize = CGSizeMake(width, width / aspectRatio);
            }
            break;
    }

    return CGRectMake(bounds.origin.x + (width - videoSize.width) / 2.0,
                      bounds.origin.y + (height - videoSize.height) / 2.0,
                      videoSize.width,
                      videoSize.height);
}

@end

@implementation NSString (NSStringWithTrim)

- (NSString *)trim {
    return [self stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end
