#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface FFOverlay : NSObject
+ (instancetype)shared;
- (void)show;
- (void)hide;
- (void)drawPlayers:(NSArray *)players;
// #95: orientation sync — rebuild window geometry when the actual
// interface orientation differs from what the window was built for.
- (void)syncOrientationIfForeground;
@end
