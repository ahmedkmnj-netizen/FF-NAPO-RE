#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// ============================================================
// EXPANDED GAME READER — chi tiết hơn từ NAPO-ESP-FF REA
// Đọc entity list, vehicle, knock state, etc.
// ============================================================

@class FFPlayer;

// #126: calibrated per-entity world-position read (FFPosCache drives the
// ext-walk/native-walk cache) — the aim tick calls this at aim rate for
// the single chosen target so it tracks a running enemy tighter than
// the 30 Hz ESP pos phase.
#import "FFGame.h"

// #157: single source of truth for the UNVERIFIED approx head/chest
// heights (standing 1.6 m / prone 0.55 m — head; prone chest 0.45 m /
// standing chest 1.15 m). UNVERIFIED until the bone probe (0x718-0x778)
// identifies the real head node on device — never re-tuned by hand.
float FFApproxHeadHeight(BOOL knocked);
float FFApproxChestHeight(BOOL knocked);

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

// --- scoped (ADS) view helpers -------------------------------------
// #135/#144: the projection focal CHANGES when the scope opens.
// ESP tracks the TRUE scope magnification — boxes scale by _adsZ.
- (float)effectiveZoom;                 // 1 = hip-fire, >1 = scope magnification
- (BOOL)scopedViewActive;               // YES while scoped (|adsZ|>1.02)
- (BOOL)adsActive;                    // ADS/scope flag
// World-space look direction derived from the validated VP matrix
// (negated row 3). Used to self-calibrate the aim-quaternion convention.
- (BOOL)viewForward:(float *)out;
- (float)aimRadiusPxForFov:(float)fovDeg
                       width:(float)w
                      height:(float)h;

// Get local player
- (FFPlayer *)localPlayer;

// #126 calibrated per-entity world position (fast chain, per-player cache)
- (FFVector3)readWorldPosC:(uint64_t)entity cache:(FFPosCache *)c;

// #126 camera eye copy — overlay ghost-hold guard
- (void)camEye:(float *)xyz;
// #150: YES while the camera pose walk is valid this session (the
// camera-eye source the aimbot/ESP trust). Read-only.
- (BOOL)camPoseValid;

// #150: detailed scope/prone diagnostics — where the aim is steered and
// how ESP is drawn. See the 150-series commit docs for details.
- (float)camEyeY;          // actual head height used for projection this session
- (BOOL)camEyeBoneSource;  // YES = bone transform read gave a valid head height (crouch-aware), NO = fallback 1.6 m
- (void)scopeDiag;         // one-shot state dump for the log panel (scope/aim/ESP state)
- (int)adsEdgesThisSession; // total scope-flag edges (telemetry)
- (int)scopeSwapsThisSession;  // edges where the camera transform actually swapped
- (int)scopeNoSwapsThisSession; // edges with no camera transform change (telemetry)

// #127 last w2s failure reason: 1 calib, 2 behind, 3 up-degenerate,
// 4 fwd-degenerate, 5 VP-w, 6 nonfinite, 7 pose-center-reject, 8 ndc
- (int)projWhy;

// #128 HUD fire/ADS trigger: UIInGameScene.m_FireController ->
// UIHudButtonBaseController.IsButtonDown (fire held), and
// m_SightCtrl -> UIHudSightController.m_bSighting (scope
// open) + IsButtonDown (aim button held). Crosshair
// m_IsFiring is a backup fire signal (see FFOffsets.h for v1.135.2 offsets).
// Returns firing != 0.
// *aimType is (m_bSighting || aim-button-held) — the ADS/scope
// predicate; 1 = scoped/aiming. NOTE: this is NOT a stable "one
// transition" signal — the game can toggle it for a frame or two
// without the camera transform changing; consumers must key camera
// swaps off the transform, not off this flag.
- (BOOL)readFireState:(int *)aimType;

// #129 real bones for the aimbot — Player ITransformNode head@0x6D0 /
// chest@0x6E0 / neck@0x6D8 → node+0x10 Transform → posExt world pos.
// STALE v1.135.2: fields moved to 0x718-0x768 (semantics unknown, not
// mappable by batch) — refreshBones always reports unresolved and the
// aimbot falls back to approx offsets.
// boneMapDiag logs the node heights (0x718..0x768) once/15 s.
- (void)refreshBones:(FFPlayer *)p;
- (void)boneMapDiag:(FFPlayer *)p;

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
- (BOOL)vpOK;
- (float)tanH;     // hip tan-half currently used by project()
- (uint64_t)vpNat; // camera-native VP slot being probed (0 = none)
- (uint32_t)vpOff; // offset of the matrix inside the native
       // #150: VP matrix probed and applied this frame (vs lookAt fallback)
- (BOOL)vpIsStale;   // #103: current VP matrix failed per-frame validation   // #100 invalidate a bad probed matrix → lookAt fallback
- (CGPoint)w2sX:(float)x y:(float)y z:(float)z;
// #95: keep projection target in sync with the OVERLAY view bounds
// (portrait NAPO view = 414x736, FF landscape view = 736x414).
- (void)setScreenW:(float)w h:(float)h;

// #112: fill/refresh the roster nickname map (nameplate → PlayerData).
// Reads the shared sUIBKlass (fire path sets it via async classScan);
// never scans synchronously on the scan queue (#148).
- (void)rosterEnsure;

@end

// #112: roster nickname for an entity (HMGPJFPFGNN key @Player+0x480) —
// nil when the map is empty or the key has no nameplate entry.
NSString *FFRosterNameForEntity(uint64_t addr);
NSString *FFRosterKeyDiag(uint64_t addr);   // #120 one-shot key compare

// ============================================================
