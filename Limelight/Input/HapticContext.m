//
//  HapticContext.m
//  Moonlight
//
//  Created by Cameron Gutman on 9/17/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "HapticContext.h"

@import CoreHaptics;
@import GameController;

@implementation HapticContext {
    GCControllerPlayerIndex _playerIndex;
    CHHapticEngine* _hapticEngine;
    id<CHHapticPatternPlayer> _hapticPlayer;
    BOOL _playing;
}

-(void)cleanup {
    id<CHHapticPatternPlayer> player;
    CHHapticEngine* engine;
    @synchronized (self) {
        player = _hapticPlayer;
        engine = _hapticEngine;
        _hapticPlayer = nil;
        _hapticEngine = nil;
        _playing = NO;
    }
    if (player != nil) {
        [player cancelAndReturnError:nil];
    }
    if (engine != nil) {
        engine.stoppedHandler = ^(CHHapticEngineStoppedReason stoppedReason) {};
        engine.resetHandler = ^{};
        [engine stopWithCompletionHandler:nil];
    }
}

-(void)setMotorAmplitude:(unsigned short)amplitude {
    @synchronized (self) {
        NSError* error;

        // Check if the haptic engine died
        if (_hapticEngine == nil) {
            return;
        }
        
        // Stop the effect entirely if the amplitude is 0
        if (amplitude == 0) {
            if (_playing) {
                [_hapticPlayer stopAtTime:0 error:&error];
                _playing = NO;
            }
            
            return;
        }

        if (_hapticPlayer == nil) {
            // We must initialize the intensity to 1.0f because the dynamic parameters are multiplied by this value before being applied
            CHHapticEventParameter* intensityParameter = [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:1.0f];
            CHHapticEvent* hapticEvent = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:[NSArray arrayWithObject:intensityParameter] relativeTime:0 duration:GCHapticDurationInfinite];
            CHHapticPattern* hapticPattern = [[CHHapticPattern alloc] initWithEvents:[NSArray arrayWithObject:hapticEvent] parameters:[[NSArray alloc] init] error:&error];
            if (error != nil) {
                Log(LOG_W, @"Controller %d: Haptic pattern creation failed: %@", _playerIndex, error);
                return;
            }
            
            _hapticPlayer = [_hapticEngine createPlayerWithPattern:hapticPattern error:&error];
            if (error != nil) {
                Log(LOG_W, @"Controller %d: Haptic player creation failed: %@", _playerIndex, error);
                return;
            }
        }

        CHHapticDynamicParameter* intensityParameter = [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:amplitude / 65535.0f relativeTime:0];
        [_hapticPlayer sendParameters:[NSArray arrayWithObject:intensityParameter] atTime:CHHapticTimeImmediate error:&error];
        if (error != nil) {
            Log(LOG_W, @"Controller %d: Haptic player parameter update failed: %@", _playerIndex, error);
            return;
        }
        
        if (!_playing) {
            [_hapticPlayer startAtTime:0 error:&error];
            if (error != nil) {
                _hapticPlayer = nil;
                Log(LOG_W, @"Controller %d: Haptic playback start failed: %@", _playerIndex, error);
                return;
            }
            
            _playing = YES;
        }
    }
}

-(id) initWithGamepad:(GCController*)gamepad locality:(GCHapticsLocality)locality {
    if (gamepad.haptics == nil) {
        Log(LOG_W, @"Controller %d does not support haptics", gamepad.playerIndex);
        return nil;
    }
    
    if (![[gamepad.haptics supportedLocalities] containsObject:locality]) {
        Log(LOG_W, @"Controller %d does not support haptic locality: %@", gamepad.playerIndex, locality);
        return nil;
    }
    
    _playerIndex = gamepad.playerIndex;
    _hapticEngine = [gamepad.haptics createEngineWithLocality:locality];
    
    NSError* error;
    [_hapticEngine startAndReturnError:&error];
    if (error != nil) {
        Log(LOG_W, @"Controller %d: Haptic engine failed to start: %@", gamepad.playerIndex, error);
        return nil;
    }
    
    __weak typeof(self) weakSelf = self;
    _hapticEngine.stoppedHandler = ^(CHHapticEngineStoppedReason stoppedReason) {
        HapticContext* me = weakSelf;
        if (me == nil) {
            return;
        }
        
        @synchronized (me) {
            Log(LOG_W, @"Controller %d: Haptic engine stopped: %p", me->_playerIndex, stoppedReason);
            me->_hapticPlayer = nil;
            me->_hapticEngine = nil;
            me->_playing = NO;
        }
    };
    _hapticEngine.resetHandler = ^{
        HapticContext* me = weakSelf;
        if (me == nil) {
            return;
        }
        
        @synchronized (me) {
            Log(LOG_W, @"Controller %d: Haptic engine reset", me->_playerIndex);
            me->_hapticPlayer = nil;
            me->_playing = NO;
            [me->_hapticEngine startAndReturnError:nil];
        }
    };
    
    return self;
}

+(HapticContext*) createContextForHighFreqMotor:(GCController*)gamepad {
    return [[HapticContext alloc] initWithGamepad:gamepad locality:GCHapticsLocalityRightHandle];
}

+(HapticContext*) createContextForLowFreqMotor:(GCController*)gamepad {
    return [[HapticContext alloc] initWithGamepad:gamepad locality:GCHapticsLocalityLeftHandle];
}

+(HapticContext*) createContextForLeftTrigger:(GCController*)gamepad {
    return [[HapticContext alloc] initWithGamepad:gamepad locality:GCHapticsLocalityLeftTrigger];
}

+(HapticContext*) createContextForRightTrigger:(GCController*)gamepad {
    return [[HapticContext alloc] initWithGamepad:gamepad locality:GCHapticsLocalityRightTrigger];
}

@end
