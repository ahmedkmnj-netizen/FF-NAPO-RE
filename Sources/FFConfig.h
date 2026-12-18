#pragma once
#import <Foundation/Foundation.h>

// ============================================================
// CONFIG — settings management (JSON persistence)
// ============================================================

@interface FFConfig : NSObject

+ (instancetype)shared;

// ESP
@property (nonatomic) BOOL espEnabled;
@property (nonatomic) BOOL espBoxes;
@property (nonatomic) BOOL espHealth;
@property (nonatomic) BOOL espName;
@property (nonatomic) BOOL espDistance;
@property (nonatomic) BOOL espSnapline;
@property (nonatomic) BOOL espSkeleton;
// #139: draw teammates. Default OFF so a teammate never flips into/out of
// the draw set when an enemy enters/leaves the radius (the old allMateFrame
// logic drew mates ONLY while no enemy was present, then switched to enemies
// the moment one appeared — the reported flicker).
@property (nonatomic) BOOL espTeammate;
@property (nonatomic) float espMaxDistance;

// AIM
@property (nonatomic) BOOL aimEnabled;
@property (nonatomic) float aimFov;
@property (nonatomic) float aimSmooth;
@property (nonatomic) BOOL aimTeamCheck;
@property (nonatomic) int aimBone; // 0=head, 1=chest, 2=body, 3=neck
// #136
@property (nonatomic, readonly) BOOL aimAlwaysOn; // kept for binary compat — ALWAYS NO: always-on removed (aim only while shooting)
@property (nonatomic) BOOL aimBumpCount;       // tăng CallSetAimRotationCount sau mỗi lần ghi
@property (nonatomic) BOOL aimRotateDirFallback; // ghi m_CurrentRotateDirection khi quat bị ghi đè
@property (nonatomic) BOOL aimDriveCamera;      // #161: lái yaw/pitch của CAMERA (kênh game thật sự đọc khi bắn)
@property (nonatomic) float aimMaxTurnRate;    // deg/s — trần tốc độ quay mỗi tick
@property (nonatomic) float aimSnapDeg;        // deadband (deg) để snap hẳn vào đích
@property (nonatomic) int aimPitchSign;        // 0 = tự dò, 1 / -1 = ép cố định

// MISC
@property (nonatomic) BOOL noRecoil;
@property (nonatomic) BOOL speedHack;
@property (nonatomic) float speedMultiplier;

// Save/Load
- (void)save;
- (void)load;
- (void)resetDefaults;

@end
