//
//  main.m
//  Moonlight
//
//  Created by Diego Waxemberg on 8/30/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

#import "AppDelegate.h"

#define SDL_MAIN_HANDLED
#if !__has_include(<SDL3/SDL.h>)
#error "Missing dependencies. Please run 'python3 setup-deps.py' to fetch prebuilt libraries."
#endif
#import <SDL3/SDL.h>
#import <SDL3/SDL_main.h>

int main(int argc, char * argv[])
{
    @autoreleasepool {
        SDL_SetMainReady();
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
