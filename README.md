# FF-NAPO-RE

Free Fire ESP/Aimbot — **dylib injection** approach (giống mkiw1464-debug/hshshhzhzhzbz).

## Cơ chế

```
1. BUILD DYLIB → NAPOESP.dylib (arm64, iOS)
2. INJECT vào Free Fire IPA → load command @executable_path/NAPOESP.dylib
3. SIGN với ldid
4. IPA modded → cài qua TrollStore/Esign/Sideloadly
5. Khi FF chạy → dylib tự load → IL2CPP resolve → scan RAM → ESP/Aimbot
```

**KHÔNG phải tweak deb** — dylib được tiêm thẳng vào game IPA.

## Cấu trúc

```
├── auto_offset.py          # Tự tìm offsets từ dump.cs
├── Makefile                # Build dylib (Theos)
├── Sources/
│   ├── FFOffsets.h         # Offsets
│   ├── FFCore.h/.mm        # IL2CPP runtime API
│   ├── FFMemory.h/.mm      # Memory R/W (in-process scan)
│   ├── FFGame.h/.mm        # Game state
│   ├── FFGameReader.h/.mm  # Entity list reader
│   ├── FFCheat.h/.mm       # Main engine
│   ├── FFAim.h/.mm         # Aimbot math
│   ├── FFOverlay.h/.mm     # ESP overlay
│   ├── FFTouch.h/.mm       # Touch injection
│   ├── FFMenu.h/.mm        # Menu
│   ├── FFConfig.h/.mm      # Settings
│   ├── FFAntiDetect.h/.mm  # Anti-detect
│   └── FFEntry.m           # Constructor entry
├── Scripts/
│   └── inject_ff.sh        # Script tiêm dylib vào FF IPA
└── .github/workflows/
    └── build.yml           # CI: build dylib + inject
```

## Build

```bash
# Build dylib
make package

# Hoặc dùng GitHub Actions → download artifact
```

## Inject vào FF IPA

```bash
# Tự động (script)
./Scripts/inject_ff.sh freefire.ipa NAPOESP.dylib output.ipa

# Hoặc thủ công
unzip freefire.ipa -d ff/
cp NAPOESP.dylib ff/Payload/*.app/
insert_dylib --inplace "@executable_path/NAPOESP.dylib" "ff/Payload/*.app/FreeFire"
ldid -S "ff/Payload/*.app/FreeFire"
cd ff && zip -r ../output.ipa Payload
```

## Offsets

```bash
# Sources/FFOffsets.h is hand-written for v1.135.2 — DO NOT re-run
# auto_offset.py; it is SUPERSEDED (renamed field names no longer match
# its regexes) and would write stale values.
# Manual regeneration workflow (per dump chain):
#   1. git clone sharpdude/il2cppdumper; build; dump global-metadata.dat
#   2. fetch the new build's dump.cs
#   3. diff class layouts vs the previous build
#   4. hand-edit Sources/FFOffsets.h for the changed fields
#   5. commit + CI build + device-verify
```

## Lỗi đã sửa (bản hiện tại)

`docs/DEEP_ANALYSIS.md` mô tả chi tiết nguyên nhân gốc và cơ chế từng bản sửa.
`docs/PHAN_TICH_SOURCE_2026-12-18.md` là bản **đối chiếu offset đầy đủ với `dump.cs`**
(76/76 define) + phân tích luồng chạy + danh sách giá trị phải test trên máy.

| Triệu chứng | Nguyên nhân gốc | Bản sửa |
|---|---|---|
| ESP nặng CPU/GPU khi đông người | 10–40 `vm_read` cho mỗi người chơi mỗi lần refresh; cấp phát `NSValue` + `UIBezierPath` theo người chơi mỗi frame; vẽ lại toàn màn hình 60 Hz kể cả khi scene tĩnh | Cadence đọc thích ứng theo số người; frame buffer liền mạch; vẽ bằng `CGPath`; băm hình học để bỏ repaint khi tĩnh; giới hạn 30 Hz khi >14 box |
| ESP thu nhỏ + lệch khi bật scope | Chỉ học focal hip (`r1` 1.35–1.90), ép `_adsZ = 1` khi scope phóng to focal (`m5 ≈ 2.1–2.8`); fallback lookAt còn sai parallax | Hai slot focal riêng (`_tanH` / `_tanHScope`); `zs = tanH_hip / tanH_scope` nhân độ lệch khỏi tâm; VP matrix (đã bake camera scope) được ưu tiên khi zoom |
| Aim "câm" khi cầm súng | Aim bị chặn bởi `readFireState`, hàm phụ thuộc `classScan` và hay trả `NO` mãi | Aim chỉ bật KHI BẮN (gate strict theo `readFireState`), firing-hold window 1.25s + recoil-hold 0.9s; không còn always-on |
| Aim giật / không chặt | 30 Hz trên cùng queue với render; nlerp không có deadband; bước quay tính theo nửa góc (gấp đôi); một kênh ghi bị game ghi đè | Tick 60 Hz trên queue riêng; slerp có trần tốc độ + deadband snap; tự dò quy ước pitch; 3 kênh ghi kèm đọc ngược; bỏ ghi lặp khi giá trị còn nguyên |
| Vòng FOV aim bị zoom theo scope (báo lại #163) | `aimRadiusPxForFov` dùng focal **thực** (nhân `zs` theo #135/#144) — focal scope ~4× khiến vòng 15° phình 100 → 400+ px | Chia focal về giá trị hip (`fy /= effectiveZoom`) → vòng vẽ và điều kiện khóa cùng một số px ở hip/ADS/scope (#163) |
| CI đỏ 3 run liên tiếp | `p.bones.ok[]` / `pos[]` / `ref` ghi vào **struct property** → clang `expression is not assignable` | ghi qua `FFBoneCache` local rồi gán lại (toàn bộ 5 khối) (#158) |
| Bone/head luôn rơi về chiều cao pose | duyệt `Dictionary` bằng `_keys@0x38`/`_values@0x40` — hai field đó là **KeyCollection/ValueCollection object** (lazy, thường NULL), không phải mảng | duyệt `_entries@0x18`, entry stride 0x18, value `+0x10` (#158) |
| ESP thanh máu "nửa cây" rồi chập chờn ẩn–hiện | `readHpFor` **ưu tiên `PlayerAttributes` 0xE0..0xE8** (hằng số 100 cho avatar remote) trong khi pool var **0** mới là HP thật (167 → 48 → 196); cộng thêm `hpVarIdx` cũ (=23) còn sót từ trận trước đọc ra 0 | `PRI_VAR_HP/MAXHP` = **0/1**; thứ tự pool → legacy → attributes → giá trị cũ; bỏ latch `hpVarIdx` (#156) |
| Mở scope là ESP phình to | VP matrix đã bake độ phóng đại (`zoom` 1.00 → 3.76) nên offset pixel nhân theo zoom | Vẽ bằng `FFESPProject`: offset khỏi tâm chia `effectiveZoom` → box **giữ đúng kích thước lúc hip-fire**; aim vẫn dùng `w2sX` (#156) |
| Aim luôn nhắm một điểm, địch ngồi/nằm không đổi | `Entity+0x48 m_cachedTransformNodeDic` = **NULL** cho mọi avatar remote (`dict=0`) → `headPos` rơi về `worldPos + 1.62 m` (hằng số) | Fallback: 11 slot `ITransformNode` của `Player` (+0x2580..0x25C0) — #163 **siết envelope 2-pass** [1.25,2.15] đứng / [0.35,1.45] ngồi-nằm, cột 1.30 m; quét auto-head 1.45–2.05 m (trên bả vai) — đầu gối/nón không còn lọt làm "một chỗ cố định" (#156/#163) |
| Aim bắt không kịp địch chạy | Target chỉ được đọc lại **30 Hz** trong khi aim tick 60 Hz; gain cố định `1/smooth` chỉ đóng 1/3 sai số mỗi tick | Target refresh **60 Hz**, gain theo sai số (snap khi > 5 % focal), sàn tốc độ 2.9°/tick (#156) |
| Log đầy dòng `bones: no head node … (dict=0)` | `boneMapDiag` bị gọi **mỗi tick aim** cho mục tiêu đang khóa | 1 dòng / entity / 10 s, kèm probe 3 field pose (`0x24A4` / `0x2A58` / `0x2938`) (#156) |
| Tên / isDead theo roster không bao giờ khớp | đọc & so key **40 byte** trong khi `HMGPJFPFGNN` = **0x18** byte → kéo thêm 0x10 byte của object khác layout vào `memcmp` | `OFF_ROSTER_KEY_SIZE = 0x18`; stride `Dictionary<HMGPJFPFGNN,Player>` = 0x28 (value +0x20) (#158) |
| **#163:** xác báo HP rỗng↔nửa + box sống↔chết chập chờn | roster 2 trạng thái (miss = sống) + `updateFromAddress` suy `alive` từ pool sinh tồn 100/200 → 66 ms "sống nửa máu" mỗi 0.5 s | Roster **3 trạng thái** (−1/0/1) + **death latch** theo địa chỉ (chỉ clear khi roster báo sống 2 lần liên tiếp; 12 s TTL; đổi trận clear); áp `alive=NO/hp=0/charDead=YES` **ngay lúc publish** (#163) |
| **#163:** aim về một chỗ cố định theo từng địch, dừng ở thân không lên đầu | `camRotDriveYaw` ghi **giá trị tuyệt đối** `atan2/asin` mỗi tick (mỗi địch = 1 hướng cố định, ghi đè vòng sai số); `camRotTick` kẹt "yaw-only" vĩnh viễn khi quét lúc nhìn ngang (không có kênh pitch); resolver đầu nhận bả vai/đầu gối (envelope −0.8…2.8 m) | Vòng kín **theo sai số màn hình** (bước tăng dần `gain·atan(err/focal)`, chạy ngoài `canSkip`, tự lật dấu `sCamDSignY/P`); probe **ghi phục hồi** giá trị gốc; **pitch-only continuation** (cursor riêng + probe stage-3) → kênh dọc; envelope đầu siết [0.30,2.15]/2-pass [1.25,2.15]↔[0.35,1.45], quét 1.45–2.05 (#163) |
| **#164:** aim vẫn không bám **đầu thật** (mọi nguồn rỗng trên remote); box sai vị trí/kích thước khi scope (user chọn "bám địch thật"); knocked bị sọc như chết | `Entity+0x48`, UMA `+0xB8`, `AvatarPropManager+0xB0` **đều NULL** trên mọi avatar remote (log: `dict=0 uma=0 node=0`) → `headPos` = `wp+1.62 m` hằng số; cổng lock dùng `w2sX` (không gian thật) trong khi vòng FOV vẽ theo focal hip → lệch `k×` khi zoom; `IsKnockedDownBleed` còn ở offset cũ 0x1258 | Nguồn đầu MỚI dump-verified: **`Player+0x16B8`** (helper `GetTransformNode` → `Dictionary<string,Transform>`), **nhóm node `0x718..0x7B0`** (19×`ITransformNode` + `Transform@0x780`, quét 2 nhóm + `posExtFull` fallback, envelope 2-pass #163); **cổng lock → `FFESPHipProject`** (cùng không gian vòng FOV), **box/snapline → `FFESPProject` TRUE** (bám đúng vị trí + kích thước khi zoom theo yêu cầu); **knocked OR `0x13C8`** (dump 1.135.2); `boneMapDiag` mở rộng `hlp/d2/k2/g718/dy/kb` (#164) |

Cài đặt mới (menu **AIMBOT**): `Turn Rate` (900°/s), `Snap` (0.6°), `Rotate Dir
Fallback`, `Bump Count`, `Pitch Sign`. ESP (#164): boxes/snapline dùng
projection **TRUE** theo scope (bám địch), vòng FOV + cổng lock giữ không gian
hip ổn định; lookAt fallback vẫn nhân zoom.

## Credits

- mkiw1464-debug/hshshhzhzhzbz — dylib injection architecture
- NAPO-ESP-FF — original RE target
- trickhook/il2cppdumper — FF dump tool
