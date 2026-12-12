# Architecture

MacFan is a Swift package. There is no Xcode project to keep in sync; `scripts/build-app.sh`
assembles the `.app` bundle from the package's products.

```
              ┌──────────────┐        XPC         ┌───────────────┐
              │  MacFan app  │ ─────────────────▶ │ macfan-helper │  (root)
              │  (SwiftUI)   │   MacFanXPC        │               │
              └──────┬───────┘                    └───────┬───────┘
                     │ reads                              │ writes
              ┌──────▼───────┐                    ┌───────▼───────┐
              │  MacFanCore  │ ─────────────────▶ │    SMCKit     │
              └──────────────┘                    └───────┬───────┘
                                                          │
                                                  ┌───────▼───────┐
                                                  │ CPrivateIOKit │ ─▶ AppleSMC, IOHID
                                                  └───────────────┘
```

## Rules of the road

1. **Reading never needs privileges; writing always goes through the helper.** The app
   process never writes to the SMC.
2. **Decisions are pure.** `CoolingPlanner`, `SpeedGovernor`, `SafetyPolicy`, `FanCurve`,
   `SensorCatalog`, `ActivityTracker` and `BatteryInfo(properties:)` take values and return values. They are
   where the interesting logic lives and they are covered by tests. Keep I/O out of them.
3. **macOS is the safe default.** Every unusual situation — no data, emergency, sleep,
   quit, crash, lost connection — ends with the fans back under macOS control.
4. **The privileged surface stays tiny.** Adding a method to `MacFanHelperProtocol` is a
   security decision. Bump `HelperConstants.protocolVersion` when you change it.

## Modules

### `CPrivateIOKit`
C only. Declares the 80-byte `SMCParamStruct` the AppleSMC user client expects, the
private `IOHIDEventSystem` functions used to read Apple Silicon temperature sensors, and
the private coalition calls (`proc_listcoalitions`, `coalition_info_resource_usage`,
`xpc_coalition_copy_info`) used for per-app CPU time.
Private symbols are bound with `__asm` labels so they never collide with IOKit's headers.

### `SMCKit`
- `SMCConnection` — open/close, read, write, key info (cached), key enumeration. Thread-safe.
- `SMCCodec` — `flt `, `fpXY`, `spXY`, `ui8/16/32`, `si8/16` ⇄ `Double`.
- `SMCFanControl` — fan readings; manual mode (`F<n>Md` + `Ftst` on Apple Silicon,
  `FS! ` bitmask on older Intel); target speed; restore.

### `MacFanCore`
- **Models** — `Sensor`, `SensorReading`, `SensorCategory` (+ thresholds), `FanStatus`,
  `BatteryInfo`, `HardwareSnapshot`.
- **Hardware** — `SensorCatalog` (key → name/category rules), `SMCSensorProvider`,
  `HIDSensorProvider`, `CompositeSensorProvider` (SMC takes precedence for individual sensors),
  `HardwareMonitor` (actor; one call → one `HardwareSnapshot`).
- **Control** — `FanCurve`, `CurvePreset`, `CoolingSettings`, `CoolingPlanner`,
  `SpeedGovernor`, `SafetyPolicy`, `PowerProfiles` (a mode per power source).
- **History** — `RingBuffer`, `HistoryStore` (raw samples for sparklines, 10-second
  averages for the last hour, peaks; memory stays flat however long MacFan runs).
- **Activity** — `ActivityTracker` (pure: process and coalition CPU time → per-app CPU %,
  helpers folded into their app) and `ActivityMonitor` (actor; reads `libproc` and
  resource coalitions). Per-process CPU time is only shared for the user's own processes,
  but coalition totals are shared for everything and include processes that already
  exited, the same data sysmond gives Activity Monitor. So system daemons (WindowServer,
  coreaudiod…) get their own rows, and short-lived children (a build in Terminal) count
  toward the app that launched them instead of "macOS". Quiet coalitions are read every
  10 s instead of every sample, and processes in a quiet app aren't read at all. The app
  only samples while a view showing the result is on screen, or during a hot moment.
- **Insights** — `HotMomentRecorder` (pure: snapshots → hot moments with culprits),
  `CoolingSampler` and `CoolingLog` (pure: steady one-minute samples → daily averages per
  workload band and `CoolingController`, macOS or one exact Smart Curve),
  `CoolingComparison` (the last 7 days against the days before, band by band: usual,
  warmer, or fans working harder), `InsightsFile` (one JSON file in Application Support).
  The app shows them as one card on Overview, and only when there's something to say.
- **Logging** — `CSVLogger` (actor).
- **Diagnostics** — `DiagnosticsReport`: the Mac, every sensor and fan, and the raw SMC
  fan and temperature keys as plain text, for bug reports (Help → Export Diagnostics…,
  `macfanctl diagnose`). Never includes a serial number, user name, paths or apps.

Stored data is a promise across updates: `InsightsData` carries a version and sets aside
files it can't read instead of overwriting them, and `SettingsFormatTests` and the
Insights tests keep files from earlier versions that must keep loading.

#### CPU readings

The CPU card and the default menu bar value use a separate HID average when available.
MacFan uses the first group with valid readings in the same order as
[btop on macOS](https://github.com/aristocratos/btop/blob/v1.4.8/src/osx/sensors.cpp#L120-L166)
(`eACC` and `pACC` together, then `PMU tdie`, then `SOC MTR Temp Sensor`).
MacFan keeps fractional degrees through averaging. When no group reports, the display
falls back to the hottest CPU sensor. History keeps the two series separate.

On M3 Pro, `Tf1*` and `Tf2*` include thermal control parameters such as the
`Tf16` and `Tf26` setpoints. They remain visible in `macfanctl keys` for diagnostics.
Sensor discovery skips them before they can reach charts, alerts or fan curves.
See [measurements on Mac15,7](https://github.com/s1mptom/GlassFan#measured-on-the-hardware).

### `MacFanXPC`
`MacFanHelperProtocol` and `HelperConstants` (bundle IDs, Mach service name, watchdog
timeout). If you fork and rename, change these and `Resources/*.plist` together.

### `MacFanHelper`
`HelperService` serializes all SMC access on one queue, validates clients with a
code-signing requirement, and runs the watchdog. `CodeSigningPolicy` derives the
requirement from the helper's own signature.

### `MacFan` (app)
- `App/` — `MacFanApp` (scenes), `AppModel` (the one observable source of truth: polling
  loop, sleep/wake, termination), `ThermalStatus` (numbers → sentence).
- `Services/` — `Preferences`, `HelperManager` (SMAppService + XPC), `FanControlEngine`
  (applies planner decisions), `AlertCenter`.
- `DesignSystem/` — tokens (`Theme`) and shared components. Use these instead of
  literal numbers and colors.
- `Features/` — one folder per screen.

## The tick

Every `refreshInterval` seconds (default 2) `AppModel.tick()`:

1. `HardwareMonitor.snapshot()` reads sensors, fans and (every 30 s) the battery.
2. `HistoryStore.record` appends to the sparklines.
3. `FanControlEngine.update` asks `CoolingPlanner` what to do and sends it to the helper.
   Manual targets are re-sent every tick; that doubles as the helper's heartbeat.
4. `AlertCenter.evaluate` and, if enabled, `CSVLogger.append`.

`AppModel.refreshNow()` cuts the wait short, so mode changes apply immediately.

## Design principles

The interface follows Apple's design guidance:

- **Answer first.** Overview leads with one sentence and what to do about it; detail is
  one level deeper.
- **Respond immediately.** Buttons react on press, numbers roll with
  `.contentTransition(.numericText)` instead of flashing, and the curve redraws on every
  pointer move.
- **Direct manipulation.** Curve points are grabbed where you touch them, resist
  progressively past their limits (rubber-banding), and spring back on release.
- **Springs, not durations.** `Theme.Motion` defines critically damped springs by default;
  a little bounce only where a gesture carried momentum.
- **Never color alone.** Every temperature level also has a symbol and a word.
- **Respect the system.** Reduced Motion swaps movement for cross-fades; system font,
  semantic colors, light and dark mode.
