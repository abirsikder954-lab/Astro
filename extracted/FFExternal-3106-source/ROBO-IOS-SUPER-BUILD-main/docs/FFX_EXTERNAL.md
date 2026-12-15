# FF External

An external (out-of-process) Free Fire module for 3106. It attaches to the
running game through the kernel R/W the app already establishes, resolves
the match state structurally — no per-version offset table — and drives an
ESP overlay plus aim assist.

```
ThreeOneOSSix/ffx/
├── FFXExternal.h          umbrella (bridged into Swift)
├── FFXKernel.{h,m}        kernel chain → task port
├── FFXTask.{h,m}          remote memory R/W, regions, modules, AOB scan
├── FFXOffsets.{h,m}       JSON offset profile
├── FFXScanner.{h,m}       structural discovery (entity array / fields / matrix)
├── FFXWorld.{h,m}         match snapshot + world→screen projection
├── FFXAimbot.{h,m}        target selection + smoothing
├── FFXHID.{h,m}           global touch injection
├── FFXESP.{h,m}           overlay view + window
├── FFXBackgroundKeeper.{h,m}  keeps the process alive while FF is frontmost
└── FFXController.{h,m}    facade + display link
ThreeOneOSSix/views/FFExternalView.swift   control panel
```

Entry point: **Features → FF External**.

## Requirements

| Item | Value |
| --- | --- |
| iOS | 17.0 – 18.7.x (kernel backend) |
| Game | Free Fire / Free Fire Max, running, **in a match** |
| Device | arm64, no jailbreak required |

The module is gated on the kernel backend on purpose. On iOS 26/27 this
project's `bad_query` / `worse_query` backends grant *sandbox* access only —
they do not provide kernel read/write, and without it there is no way to
read another process's memory on a non-jailbroken device. The feature
reports `unsupported` there rather than pretending to attach.

## Usage

1. Launch 3106, open **Features → FF External**.
2. The first time, tap **Attach to Free Fire**. The kernel chain runs
   (seconds), then the structural scan.
3. Start a match **before** attaching — the entity array does not exist in
   the lobby, so a scan there finds nothing.
4. Tune ESP and aim assist. Settings persist across launches.

The status card shows the resolved layout, e.g.:

```
12 entities · pos 0x1c0 · hp 0x2b8 · team 0x1a4 · name 0x2e0 · matrix ok
```

If `pos`/`hp`/`name` read `0x0`, discovery could not pin that field — see
*Offsets* below.

## How discovery works

Free Fire is an il2cpp title. Every managed object begins with an
`Il2CppClass *klass` word that is identical for all instances of a class.
That is the only signature in the process that survives a game update.

1. **Entity array** — scan writable regions for a run of ≥ 2 pointers whose
   targets share one `klass` word. This is the `List<Player>` backing array;
   the klass is stored and used as a cheap tamper check on every frame.
2. **Field offsets** — resolved against the objects themselves:
   - *name*: pointer to a length-prefixed UTF-16 string, printable ASCII
   - *position*: three finite floats with a non-zero spread across entities
   - *health / max health*: adjacent floats, `health ≤ max`, at least one
     entity above 50
   - *team*: small int (`0…100`) that varies between entities
   - *dead*: 0/1 byte that is exercised
3. **View matrix** — a 4×4 column-major matrix with `m[15] ≈ 1`,
   `m[3] = m[7] = m[11] = 0` that projects ≥ 60 % of entity positions
   inside NDC bounds with positive clip W.

Everything is read through a 64 KiB page-cached reader
(`FFXPageCache`), because the scan touches tens of thousands of pages and
one `mach_vm_read_overwrite` per hop would take minutes.

## Offset profile

Pinning offsets skips the heuristic. The profile lives at
`Documents/FFXOffsets.json` and is editable in-app
(**Offsets → Edit offset profile**).

```json
{
  "process_names": ["FreeFire", "Free Fire", "FreeFireMax"],
  "unity_module": "UnityFramework",
  "entity_list_chain": {
    "module": "UnityFramework",
    "base": 0,
    "offsets": [4200000, 24, 48]
  },
  "local_player_chain": { "module": "UnityFramework", "base": 0, "offsets": [] },
  "camera_chain":       { "module": "UnityFramework", "base": 0, "offsets": [] },
  "list":   { "items": 16, "size": 24, "capacity": 28 },
  "player": {
    "name": 728, "team": 420, "health": 696, "max_health": 700,
    "position": 448, "rotation": 460, "is_dead": 0,
    "bones": 0, "bone_stride": 8
  },
  "camera": { "view_matrix": 0, "fov": 0 },
  "aimbot": { "aim_bone": 0, "head_bone": 0, "max_distance": 40000 }
}
```

A chain resolves as `module + offsets[0]`, then dereferences for each
following offset. Leave `offsets` empty to auto-resolve.

## Aim assist

Aim is applied by **dragging**, not by writing angles: `FFXHID` dispatches
global digitizer finger events, and each frame the finger moves by
`delta / smoothing` toward the target. The game receives ordinary touch
input, so no game memory is written.

- `smoothing = 1` snaps; 20 eases in.
- `humanize` adds sub-pixel jitter so the drag is not perfectly linear.
- `triggerbot` taps when the crosshair is within `trigger_radius`.

The app stays alive while Free Fire is foreground via a silent, mixed
`AVAudioSession` (`UIBackgroundModes: audio`). Without it iOS suspends the
process and both the memory loop and aiming stop.

## ESP

`FFXOverlayWindow` is a transparent, non-interactive `UIWindow` at
`UIWindowLevelAlert + 100`, redrawn from the controller's display link. It
draws:

- boxes derived from projecting `position` and `position + 180 cm`
- health bars, names, distances
- the FOV circle and crosshair

**Limitation, stated plainly:** an app's own windows are only visible while
that app is in the foreground, so the overlay renders over the 3106 UI, not
over a full-screen Free Fire. Drawing on top of the game needs the renderer
running inside the game process — `FFXESPView` is written to be dropped into
an injected payload dylib for exactly that, but the injector is not part of
this module. Everything else (memory, world model, aim assist) works
externally as shipped.

## Limitations

- **iOS 17.0 – 18.7.x only.** See *Requirements*.
- **Match required.** The entity array does not exist outside a match.
- **Heuristics can stick.** If the scan latches onto a different pointer
  array after a large update, pin the chain in the offset profile.
- **Anti-cheat.** Free Fire runs Tencent ACE. This module only *reads*
  memory; the single write is a `CS_GET_TASK_ALLOW` bit set and restored
  within a few instructions around `task_for_pid`. Even so, an external
  task port is observable, and no external can promise otherwise.
- **No bone ESP.** Bone offsets are not resolved; the box is derived from
  the entity position plus a fixed height.

## Troubleshooting

| Symptom | Cause |
| --- | --- |
| `Kernel unavailable — This iOS version has no kernel backend` | iOS 26/27, or the kernel chain failed at launch |
| `Free Fire is not running` | Game not launched, or the process name differs — add it to `process_names` |
| `Could not locate the entity array` | In the lobby; or the scan needs a pin |
| `Touch injection unavailable` | The private HID symbols did not resolve (Simulator, or a hardened build) |
| Overlay invisible | Expected while Free Fire is foreground — see *ESP* |
| Entity list lost after a match | Normal: detach and re-attach |

## Tests

```bash
bash Tests/run_ffx_tests.sh
```

Checks project registration (all four `project.pbxproj` places), localization
parity across the four languages, and the default profile invariants. Runs
without Xcode.
