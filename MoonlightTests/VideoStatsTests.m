//
//  VideoStatsTests.m
//  Moonlight TV Tests
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import <XCTest/XCTest.h>

#import "VideoStats.h"

@interface VideoStatsTests : XCTestCase
@end

@implementation VideoStatsTests

- (void)testNetworkDropPercentIsShareOfTotalFrames {
    // A 1 second window at 60 FPS in which the network dropped 6 of the 60 frames
    video_stats_t stats = { .startTime = 100.0, .endTime = 101.0, .totalFrames = 60, .networkDroppedFrames = 6 };
    XCTAssertEqualWithAccuracy(VideoStatsNetworkDropPercent(&stats), 10.0f, 0.001f);
}

- (void)testNetworkDropPercentDoesNotDependOnWindowLength {
    // A 2 second window at 60 FPS in which the network dropped 3 of the 120 frames
    video_stats_t stats = { .startTime = 100.0, .endTime = 102.0, .totalFrames = 120, .networkDroppedFrames = 3 };
    XCTAssertEqualWithAccuracy(VideoStatsNetworkDropPercent(&stats), 2.5f, 0.001f);
}

- (void)testNetworkDropPercentWithNoFramesIsZero {
    video_stats_t stats = { .startTime = 100.0, .endTime = 101.0 };
    XCTAssertEqual(VideoStatsNetworkDropPercent(&stats), 0.0f);
}

@end
