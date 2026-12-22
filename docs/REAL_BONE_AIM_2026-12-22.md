# #246 — AIM ĐẦU THẬT QUA OFFSET ĐÃ XÁC MINH (2026-12-22)

## Yêu cầu

Aimbot "không hề tìm vị trí thật của đầu địch trong trận thật mà lại cứ aim
về 1 chỗ khác hoàn toàn với vị trí đầu thật" — ESP ổn, aim sai gốc. Dùng
bảng `BoneOffsets.md` (symbol-verified, "KHÔNG ĐOÁN") để lấy offset thật
và viết lại đường aim vào đầu thật.

## Nguyên nhân gốc (đã chốt bằng đọc mã + dump)

Mọi nguồn "đầu" trước đây đều không biết **field nào là đầu**:

| Nguồn cũ | Vấn đề |
|---|---|
| `Entity+0x48` dict / UMA / AvatarProp | NULL trên mọi avatar remote (log `dict=0 uma=0`) |
| `Player+0x16B8` dict + quét node group 0x718–0x7B0 | tìm theo TÊN trong cache, nhưng vị trí thì compose bằng mo (matrix offset) **latch từ entity root** — với bone native mo đó cho ra **avatar root** (dy=0.00, #165/#166) |
| `sHeadNodeOff` quét hình học 1.45–2.05 m | latch được vai/nón/prop — "aim về một chỗ cố định" |
| pose chain +0x710/+0xBB8/+0xF18 | buffer pose trễ 0.3–1 s, kềnh cạnh heap (+0x18C/0x1B4 đọc ra ngoài object) |
| stance table `worldPos + 1.34` | hằng số — sai khi địch ngồi/nằm/chạy |

`BoneOffsets.md` (2026-12-22, decode từ `UnityFramework` 207.215.760B +
global-metadata v31) chốt **identity** — phần mà mọi bản trước đều đoán:

| Offset | Field | Getter (symbol-verified) | Rig |
|---|---|---|---|
| **0xA98** | `AEBHJNEMBIC` | `get_HeadBoneTransform()` | `bone_Head` |
| **0x720** | `HMLALBOMDAL` | `GetHeadTF()` (alias) | (đầu) |
| 0x730 | `KNJOKBDGPMN` | `GetChestPos(bool)` đọc nó | ngực |
| 0x25C0 | `KLKFBKEJOCK` | `get_NeckBone()` | `bone_Neck` |
| 0xAA0 | `DNHGJONNPIJ` | `get_HipsBoneTransform()` | `bone_Hips` |
| 0x748 | `AAPGFKBKNCI` | `RootTF()` | `bone_Root` |

Layout node (dump-verified trên cả `TransformNode`, `ADMNGLOGIDL`,
`GCommon.TransformNode`): `node+0x10` = managed `UnityEngine.Transform`
→ `+0x10 m_CachedPtr` = native Transform.

## Bản sửa — `Sources/FFBoneReal.h/.mm` (mới)

1. **Đọc thẳng field đã xác minh**: `Player+0xA98` (chính) / `+0x720`
   (alias) → `node+0x10` → managed Transform → native. Không đoán, không
   quét tên, không quét hình học làm identity.
2. **Vị trí thế giới = Fl0rk compose qua entry CỦA CHÍNH XƯƠNG** — cùng
   phép compose đã xác minh resolve entity root 60 Hz trong build này
   (entry 48 B: pos@0, quat@0x10, scale@0x20; walk `idxs` cha ≤32 hop).
   Khác biệt then chốt với #166: **mo (matrix offset) được sweep
   {0x28,0x30,0x38,0x40,0x48,0x50,0x58,0x60} × index@nat+mo+8 của BONE**,
   không dùng mo latch từ entity root (đúng experiment `bone2Diag` trong
   v61 còn nợ: "NONE of these was ever composed with a full (mo × index)
   Fl0rk sweep").
3. **Latch layout có mỏ neo**: một mo chỉ được chốt khi CÙNG lúc compose
   ra đầu (band dy 0.28–2.35, lat ≤1.25) VÀ neo (root ≈ feet, dy
   −0.35…0.55, lat ≤0.9 — hoặc ngực trong band) — layout chỉ cho ra
   root-height (lỗi #165/#166) không bao giờ latch được. 60 lần miss liên
   tiếp → reset latch, sweep lại.
4. **Band role riêng** (đầu/cổ/ngực/hông/root) chặn prop, bàn chân, body
   hàng xóm; sàn dy đầu = 0.28 m (đo thực body nằm thấp nhất 0.32) —
   root-trap dy 0.00–0.10 bị loại.
5. Cache per-Transform (mo,index) + TTL 120 s → mỗi tick chỉ còn
   ~25 read/bone; managed `get_position` (FFMgrGetTransformPos) được
   thử trước cho build dylib, no-op khi external.
6. Cross-check caller (`ffRealBoneFor:`): đầu phải nằm trên cột body của
   CHÍNH entity đó (band lặp lại theo feet của caller) — con trỏ avatar
   cũ sau respawn bị loại.

## Nối mạch

- **`refreshHeadFor:`** — rung **#R đứng đầu** (trước posePos): thành công
  → headPos/chestPos/headBoneOK/headMeasAt + học chiều cao stance
  (family-gated) + `ffHeadObserve`. ESP dot/box theo đầu thật luôn.
- **Thang chọn target của aim (`aimTickWork`)** — **rung 0 (src=9)**:
  `ffRealBoneFor:` chạy TRƯỚC tracker/pose/loose/refreshHeadFor. Aim chỉ
  steer vào `best.headPos` khi rung này (hoặc proxy đo được) trả điểm —
  rule "measured-or-hold" cũ giữ nguyên. `aimBone=1` (chest) lấy luôn
  ngực thật từ `Player+0x730`.
- Fallback: toàn bộ thang cũ (tracker → posePos → loose → refreshHeadFor
  → held 0.45 s) còn nguyên khi field trống lúc spawn/đổi avatar.

## Log trên máy (để xác nhận)

```
headReal: <name> e=0x… head=(x,y,z) dy=1.42 src=0xA98 real: head src=0xA98 mo=latched idx=12 dy=1.42
aimHead: … src=9 …            ← rung 0 thắng
aim(245) lock: … tgtHeadH=1.42 hOK=1 src=headPos
```

Nếu `real:` hiện `mo=0x?` + `idx` + `dy` hội band → compose đúng entry
đầu thật. Nếu 60 miss → `real: layout reset` rồi sweep lại; thang cũ gánh.

## Build

Theos local (iOS SDK 14.5 + sbingner toolchain): `make package
FINALPACKAGE=1` — **0 error, 0 warning**, ra `.deb` (packages/) — trước
khi push. CI `.github/workflows/build.yml` chạy đúng lệnh đó.

## File

- `Sources/FFBoneReal.h/.mm` — module mới (compose + latch + cache).
- `Sources/FFOffsets.h` — block "SYMBOL-VERIFIED BONE NODE FIELDS".
- `Sources/FFGameReader.h/.mm` — `ffRealBoneFor:head:chest:` + rung #R.
- `Sources/FFCheat.mm` — rung 0 (src=9) của thang aim.
- `Makefile` — thêm `FFBoneReal.mm`.
