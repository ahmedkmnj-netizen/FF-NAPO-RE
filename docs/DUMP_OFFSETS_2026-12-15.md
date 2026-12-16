# Game build offsets — dump 2026-12-15 (v1.135.2)

Offsets verified against the current game build (v1.135.2) `dump.cs.txt`
(metadata v31.1, 43,420 type defs / 333,790 methods) — NOT the old
v1.132.x values. Source of truth for the running code: `Sources/FFOffsets.h`
(hand-written, last verified 2026-12-15).

## Result: several old offsets are STALE

| Offset | Field | OLD | NEW |
|---|---|---|---|
| `Player+0x510` | `OriginalNickName` | `0x498` | `0x510` |
| `Player+0x898` | `TeamColorStr` | `0x818` | `0x898` |
| `Player+0x4AC` | `TeamModeID` | `0x434` | `0x4AC` |
| `Player+0x5D8` | `Speed` | `0x560` | `0x5D8` |
| `Player+0x518` | `IsClientBot` | `0x4A0` | `0x518` |
| `Player+0x13C8` | `IsKnockedDownBleed` | `0x1258` | `0x13C8` |
| `Player+0x7E8` | `PlayerAttributes*` (HP pool) | `0x768` | `0x7E8` |
| `Player+0x2930` | `BaseProfileInfo*` | `0x24D0` | `0x2930` |
| `Player+0x460` | `MainCameraTransform` | `0x3E8` | `0x460` |
| `Player+0x1C94` | `m_CurrentAimRotation` | `0x1A8C` | `0x1C94` |
| `Player+0x24EC` | `m_CurrentRotateDirection` | `0x20A4` | `0x24EC` |
| `Player+0x890` | `CallSetAimRotationCount` | `0x810` | `0x890` |
| `Player+0x480` | `PlayerData.id` roster key (40 B) | `0x408` | `0x480` |
| `MatchGame+0xC8` | `m_ReplicationEntitis` dict | `0xC0` | `0xC8` |
| `MatchGame+0xD0` | `m_LReplicationEntitis` dict | `0xC8` | `0xD0` |
| `MatchGame+0xE0` | `m_CameraControllerManager` | `0xD8` | `0xE0` |
| `UIInGameScene+0x2D0` | `m_PlayerNames` | `0x2A0` | `0x2D0` |
| `UIInGameScene+0x790` | `m_CrossHairCtrl` | `0x740` | `0x790` |
| `UIInGameScene+0x7A8` | `m_FireController` (NOT 0x758 — now `m_AuxfireCtrl`) | `0x758` | `0x7A8` |
| `UIInGameScene+0x938` | `m_SightCtrl` (NOT 0x8D8 — now a Transform) | `0x8D8` | `0x938` |
| `UIHudButtonBaseController+0xAA` | `IsButtonDown` | `0xA2` | `0xAA` |
| `UIHudSightController+0xC0` | `m_bSighting` | `0xB8` | `0xC0` |
| `UIHudCrosshairsController+0x1AA` | `m_IsFiring` | `0x18A` | `0x1AA` |
| `UIModelMatch statics` | `m_UIModelMatch` (GameFacade) | `0x318` | `0x320` |
| `UIBaseScene statics+0x20` | `Instance` instance field | `0x10` | `0x20` |

## Bones — STALE, unsupported

The 10 `ITransformNode` fields moved from `0x6B0..0x6F8` to
`0x718..0x768`. Field semantics (head/chest/neck/body) are NOT verified in
v1.135.2 — do NOT infer them. `refreshBones`/`boneMapDiag` and the aim
target are intentionally approx (+1.6 head / +1.15 chest / +1.42 neck).

## Notes

- `MatchGame+0x570` is `NJOAGCAJNEE[]` in v1.135.2 — NOT `List<Player>`;
  the old Player-list read at 0x570 was dropped.
- `PlayerData.id` (HMGPJFPFGNN) grew from 24 B to 40 B
  (`ref@0x0, uint@0x10, uint@0x14, byte@0x18, byte@0x19, ulong@0x20`).
- The `+0x158`/`+0x160` Player lists remain; entity dictionary strides
  are 16/20/24 entry-strides (pick-then-push, no default).
- ESP/aimbot NOT device-verified on this build.
