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

// The value that the stats overlay shows as "Frames dropped by your network connection"
static inline float VideoStatsNetworkDropPercent(const video_stats_t* stats) {
    float interval = stats->endTime - stats->startTime;
    return stats->networkDroppedFrames / interval;
}
