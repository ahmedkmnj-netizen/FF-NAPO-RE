# Game build offsets — dump 2026-12-15

Offsets verified against the current game build with the patched Python
Il2CppDumper (metadata v31, 43,420 type defs / 333,790 methods).

## Result: layout unchanged

Every offset in `Sources/FFOffsets.h` was re-checked against the dump; all
Player / Entity / MatchGame / Camera / HUD offsets are identical to the
values used by v1.132.x:

| Offset | Field | Dump type |
|---|---|---|
| `Player+0x1A8C` | `m_CurrentAimRotation` | `Quaternion` (16 B) |
| `Player+0x20A4` | `m_CurrentRotateDirection` | `Vector3` (12 B) |
| `Player+0x810` | `CallSetAimRotationCount` | `uint` |
| `Player+0x434` / `+0x498` / `+0x818` | `TeamModeID` / `OriginalNickName` / `TeamColorStr` | `uint` / `string` / `string` |
| `Player+0x4A0` / `+0x560` | `IsClientBot` / `Speed` | `bool` / `float` |
| `Player+0x6D0/+0x6D8/+0x6E0/+0x6E8` | head / chest / body / neck `ITransformNode*` | pointer |
| `Player+0x768` | `PlayerAttributes*` (HP pool) | pointer |
| `Player+0x1258` | `IsKnockedDownBleed` | `bool` |
| `Entity+0x28` / `+0x30` / `+0x58` / `+0x60` | `m_Recycle` / `m_EntityInfo` / `m_CachedTransform` / `m_UniqueID` | bool / inline / ptr / uint |
| `MatchGame+0xD8` | `m_CameraControllerManager` | pointer |
| `CameraControllerManager+0x40` | `CameraControllerBase[]` | array |
| `CameraControllerBase+0x40` | `Transform*` | pointer |
| `UIInGameScene+0x740` / `+0x758` / `+0x8D8` | `m_CrossHairCtrl` / `m_FireController` / `m_SightCtrl` | pointers |
| `UIHudSightController+0xB8` | `m_bSighting` | `bool` |
| `UIHudButtonBaseController+0xA2` | `IsButtonDown` | `bool` |
| `UIHudCrosshairsController+0x18A` | `m_IsFiring` | `bool` |

No offset changes are required for this build.

## One drift: `Player` profile field

`Player` now ends at `0x2468`; there is no `BaseProfileInfo*` at `0x24D0`
(the old `OFF_PLAYER_PROFILE` nickname fallback). Both read sites
(`FFGame.mm`, `FFGameReader.mm` nameDiag) are pointer-range guarded and
validate the string, so they degrade to "no name" instead of crashing. The
roster/nameplate path (`FFRosterNameForEntity`) is the primary source and is
unaffected.

## Reproduction

Full dump artifacts and the patch list are in
`/home/user/il2cpp-dump-2026-12-15/` (`README.md`, `offsets.md`,
`classes_extract.txt`, `dumper-patches.md`). The metadata source is
`global-metadata.dat` version 31 with 40-byte method definitions
(13,351,600 / 40 = 333,790 records).
