//
//  VideoStats.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#pragma once

#import <CoreFoundation/CoreFoundation.h>

typedef struct {
    CFTimeInterval startTime;
    CFTimeInterval endTime;
    int totalFrames;
    int receivedFrames;
    int networkDroppedFrames;
    int totalHostProcessingLatency;
    int framesWithHostProcessingLatency;
    int maxHostProcessingLatency;
    int minHostProcessingLatency;
} video_stats_t;

// The percent of the frames in the window that the network dropped. totalFrames
// includes the dropped frames. This is the same calculation as moonlight-qt.
static inline float VideoStatsNetworkDropPercent(const video_stats_t* stats) {
    if (stats->totalFrames == 0) {
        return 0.0f;
    }
    return (float)stats->networkDroppedFrames / stats->totalFrames * 100;
}
