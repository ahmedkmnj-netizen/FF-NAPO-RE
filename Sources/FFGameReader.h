#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// ============================================================
// EXPANDED GAME READER — chi tiết hơn từ NAPO-ESP-FF REA
// Đọc entity list, vehicle, knock state, etc.
// ============================================================

@class FFPlayer;

@interface FFGameReader : NSObject

// Log callback - set by UI to display logs
@property (nonatomic, copy) void (^logHandler)(NSString *message);

+ (instancetype)shared;

// Resolve all game objects (call once after IL2CPP init)
- (BOOL)resolve;

// Update all player data (call each tick)
- (NSArray<FFPlayer *> *)updatePlayers;
// #98: per-frame position/HP/liveness refresh — the0.5s scan only moves
// boxes at2Hz (couldn't track enemies) and never cleared dead/removed
// ones between scans. Cheap: PRI var0/1 + recycle + posExt per player.
- (void)refreshFrame:(NSArray<FFPlayer *> *)players;

// Get local player
- (FFPlayer *)localPlayer;

// #126 camera eye copy — overlay ghost-hold guard
- (void)camEye:(float *)xyz;

// #127 last w2s failure reason: 1 calib, 2 behind, 3 up-degenerate,
// 4 fwd-degenerate, 5 VP-w, 6 nonfinite, 7 pose-center-reject, 8 ndc
- (int)projWhy;

// #128 HUD fire/ADS trigger: UIInGameScene.m_CrossHairCtrl@0x740 ->
// UIHudCrosshairsController.m_IsFiring@0x18A (fire button) and
// m_CurAimType@0x15C (aim/ads state). Returns firing != 0; *aimType
// gets the aim-type int (0 = none).
- (BOOL)readFireState:(int *)aimType;

// Get current match status
- (int)matchStatus;

// Get all entities (players + vehicles + items)
- (NSArray *)allEntities;

// Get camera matrix for worldToScreen
- (void)cameraMatrix:(float *)outMatrix; // 16 floats

// Get local player position
- (void)localPosition:(float *)outPos; // 3 floats

// Fl0rk-style VP-matrix world-to-screen: beginFrameVP refreshes the
// 16-float matrix (probed once on the camera native); w2sX: uses it
// when active, otherwise falls back to our lookAt project:.
- (void)beginFrameVP;
- (void)dropVP;
- (BOOL)vpIsStale;   // #103: current VP matrix failed per-frame validation   // #100 invalidate a bad probed matrix → lookAt fallback
- (CGPoint)w2sX:(float)x y:(float)y z:(float)z;
// #95: keep projection target in sync with the OVERLAY view bounds
// (portrait NAPO view = 414x736, FF landscape view = 736x414).
- (void)setScreenW:(float)w h:(float)h;

// #112: fill/refresh the roster nickname map (nameplate → PlayerData)
- (void)rosterEnsure;

@end

// #112: roster nickname for an entity (BEADLMGGGGL key @Player+0x408) —
// nil when the map is empty or the key has no nameplate entry.
NSString *FFRosterNameForEntity(uint64_t addr);
NSString *FFRosterKeyDiag(uint64_t addr);   // #120 one-shot key compare

// ============================================================
