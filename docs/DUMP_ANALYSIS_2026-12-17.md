# Dump Analysis — 2026-12-17 (enemy head-position offset)

## Inputs
- `uploads/dump (xoá đuôi .html).7z.html` (NEW, 10,087,585 B, Dec 16 08:14) → extracted to `newdump/`
- `uploads/dumpoffset(xoá đuôi .txt và giải nén).7z.txt` (OLD, 17,848,934 B, Dec 15 05:28) → extracted to `newdump_offset/`

## FINDINGS

### 1. The NEW dump is byte-identical to the stale dump already in `dump_extract2/`
- md5 `newdump/dump.cs.txt` == md5 `dump_extract2/dump.cs.txt` == `cf7c81e9…`
- md5 `newdump/script.json` == md5 `dump_extract2/script.json` == `79ce4fceb0d…`
- md5 `newdump/README_dump.txt` == md5 `dump_extract2/README_dump.txt`
- **Conclusion: the "new" dump adds NO new static offset.** Only the old dump should be consulted, and only for what it verifies.

### 2. The 10+ bone nodes are NOT statically mappable to head/chest/neck
- `Player` class (TypeDefIndex 34092, newdump line ~1000068) carries **13 `GCommon.ITransformNode` fields** (0x718–0x778):
  `JPACKCKBADE, HMLALBOMDAL, INEPNBALPHG, KNJOKBDGPMN, KADGPAFBOAC, EECJAPHIMMI, AAPGFKBKNCI, DPLNKFDAHPP, APHIAECBMMD, EEFKPLNIDLN, OFOPKIODGPG, EFHCJPCCEHA, MKDLGMJMGGK` + `DHAEKPLOBKB` (Transform) @0x780 + 6 more (0x788–0x7B0).
- **No strings, no IL** (README: "String literals bị mã hóa"; il2cpp metadata v31.1 with encrypted strings). Node semantics are only reachable at runtime via `Entity.GetTransformNode(string name)` (string argument, encrypted).
- Static analysis cannot map which of the 13 fields is the head. The standing rule ("No bone wiring"; 0x718–0x768 semantics unknown) therefore stands.

### 3. What IS verifiable statically (unchanged)
- `OFF_PLAYER_IS_KNOCKED = 0x13C8` (IsKnockedDownBleed) — already confirmed.
- Entity chain: `m_CachedTransform @0x58` → `m_CachedPtr @0x10` → native walk (posExtFull). Verified, in use.
- `AttackableEntity.GetAttackableCenterWS()` / `GetHitDamagePos()` / `GetAttackableRadius()` are **methods**, not fields — unusable without IL/binary.
- `Collider @0x7B8` (UnityEngine.Collider) — reading the capsule bounds requires the native capsule layout, which is not in metadata and is out of scope.

### 4. The honest way to FIND the head offset — runtime probe (added this session)
- `boneMapDiag:` now logs ALL 13 bone-field world heights every 2 s for the aim target.
- Head = the field at ~+1.6 m (standing) / ~+0.5 m (lying down). Once identified on device, that offset + the node type are documented here and wired explicitly. **Nothing new to tune before that.**

## NOT DOING
- No hand-tuning of 1.6 / 0.55 constants beyond the clearly-labeled approx fallback.
- No static invention of a head offset from this dump.
