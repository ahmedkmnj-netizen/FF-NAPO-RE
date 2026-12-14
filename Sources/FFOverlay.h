#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// #129 ONE serial thread for the whole ESP pipeline (frame build +
// aim compute share this queue); the main thread only paints drawRect.
dispatch_queue_t FFESPQueue(void);
dispatch_queue_t FFESPBoneQueue(void);

// AIM has its own serial queue: the aim tick must never be queued
// behind a full ESP frame (that made aim writes land late/jittery).
dispatch_queue_t FFAimQueue(void);

@interface FFOverlay : NSObject
+ (instancetype)shared;
- (void)show;
- (void)hide;
- (void)drawPlayers:(NSArray *)players;
@end
