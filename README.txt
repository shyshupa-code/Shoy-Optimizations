shoy 8.1.0 - Windows gaming and latency optimizer

START
  Double-click start_shoy.bat. shoy asks for administrator rights by itself.
  create_shortcut.bat puts a shortcut with the shoy icon on the Desktop and in the Start menu.
  Folder names with spaces work. Only one shoy window can run at a time.
  The launcher uses a process-level "-ExecutionPolicy Bypass" (nothing is changed on your system).
  A company policy that requires signed scripts cannot be bypassed, shoy tells you in that case.

THE 4 PROFILES (Dashboard, card "Profiles")
  Balanced (~110-130 processes)   everyday use: audio, Wi-Fi/LAN, Bluetooth, Update, Store, anti-cheat all work.
  Competitive / Ultra-Low (~80)   strips services, tasks, background apps, OneDrive, Widgets/Copilot, printing,
                                  biometrics, Xbox/Store background, search indexing, updaters and browser helpers,
                                  SysMain, core parking, power throttling. Before it starts, shoy shows exactly
                                  which comfort functions are paused.
  Laptop (AC)                     Balanced plus input/scheduling tweaks, but NO core parking, NO throttling changes,
                                  NO aggressive service cuts. Warns when you are on battery.
  Full restore                    undoes every profile tweak, restores services, tasks and autostarts from the backup,
                                  imports the registry keys and power plan of the OLDEST snapshot, restarts helpers.
  ~80 is a target, not a promise: the real number depends on Windows build, drivers and installed launchers.
  The gap analysis tells you why the rest still runs.





NEW IN 8.1.0
  Checkup error "Index auf ein NULL-Array" fixed. Cause: three tables (ring animation targets and the CPU history)
    were never created, so the first ring update of the Checkup and the dashboard sparkline failed. This also
    removes the error at the start of the dashboard (live PC model).
  MAX Engine and Network pages removed again. The wallpaper image is removed.
  Intro: much bigger scanner eye, shock waves, pulsing glow, hex data streams on both sides, 8 scan lines,
    scrambled title typing with flash and screen shake. Click anywhere to skip.
  Network tweaks (new group): Receive Segment Coalescing off, network card never sleeps, Wi-Fi power saving off,
    Windows Update bandwidth limit, no LLMNR broadcasts, no negative DNS cache. Measure ping, jitter and loss
    in the Checkup before and after: there is no promise of zero delay, only less avoidable delay.
  Tuning: per-game graphics card, per-game high CPU priority (removable), start a game once with high priority,
    clear shader caches, flush DNS, reset network stack, sfc, DISM, Game Mode settings.
  The name is written shoy everywhere.

NEW IN 8.0.0
  Intro: a scanner-eye logo (original design, see shoy-icon.svg) spins in, scans system, CPU, RAM, GPU, mouse and
    keyboard for real, then types "shoy optimizations". Click anywhere to skip. New shoy.ico / shoy_logo.png.
  Input Engine: finds mouse and keyboard through Windows Plug and Play (name the device reports, vendor id, product
    id, connection, hardware id) and rates the result: Exact model / Probable / Unknown. It never invents a model.
    A wireless receiver or a generic driver name is shown as Probable. The list updates when a device is plugged
    in or removed. Each device shows what is available for it and what is not, and why.
  Device database: devices.json in the shoy folder (profiles, devices seen, no duplicates, unknown and old entries
    counted). Two profiles are included. Add more by editing the file; PIDs are left empty until you verify them.
  Device rules: Input lag preset, keyboard tweaks and USB power tweaks are switched off in the Tweaks page when no
    matching device is present.
  Not possible from a script, and not faked: reading DPI or onboard memory of a mouse, Rapid Trigger or actuation
    point of a keyboard (only shown when the database lists the vendor as supporting it), exact controller polling.

NEW IN 7.2.0
  Checkup rebuilt: all rows appear at once as "checking ..." and fill in one by one (quick checks first).
    Slow checks (drivers, storage, network, display) run in the background with a 15 second limit, so one
    stuck check can no longer freeze the page. Every check that takes longer than 1.5 s is written to the log.
  Live PC model rebuilt: CPU, RAM, drive fill, drive activity, network speed and GPU load (Windows performance
    data, read in the background). Graphics fans follow the GPU, the case fan follows the CPU, and a fan keeps
    its angle when its speed changes. Each part updates on its own, so one failing part cannot freeze the rest.
  New tweaks: Defender gentle scans (low CPU), no Windows Update upload to other PCs, kernel stays in RAM
    (16 GB or more, caution).

NEW IN 7.1.0
  Checkup: opening the page no longer risks closing shoy. The scan runs in the background with a loading card,
    cannot start twice, shows an error card instead of crashing, and the connection test fills its row a few
    seconds later. The first scan also reads refresh rate and timer correctly now (the background runner
    was missing the helper code). A global handler keeps the window open if any page throws.
  Sidebar: Dashboard, Input, Processes, Settings on top; the other nine in a collapsible group "More tools".
    One highlight pill slides to the active item. Pages crossfade and slide in from the direction of the move.
  Look: Ghost buttons, tweak/debloat/process rows and all page panels share the radius, sheen and glow of the
    dashboard. The wallpaper image is gone, the background is clean so the accent color stands out.
  Before/after moment: after a profile the dashboard counts processes, threads, handles and RAM from before to
    now. After your next restart shoy measures again and shows the real result (profile.state.json).
  Danger box: the Profiles card lists what stops or is paused for the profile under the mouse.
  Extreme tweaks: every risky tweak (input queue, network/Nagle, timer, core parking, power throttling, SysMain,
    TDR, MPO, hibernate and the earlier ones) has the EXTREME badge and a red one-line risk text.
  Gap analysis: per process "why it stays", a count by reason and the realistic floor of this PC.
  Limits are shown in the UI: no microsecond input latency, no exact DPC time, no controller polling without
    a kernel driver or ETW.
  Not run on Windows yet: this build is statically checked only. See the test list in the chat.

BEFORE ANY PROFILE
  1. A Windows restore point ("shoy").
  2. A local snapshot in  %SystemDrive%\shoy\backups\snapshot_<time>\
     services.csv, tasks.csv, powerplan.txt/.pow, 18 exported registry keys (.reg), baseline.json
  Anti-cheat (Vanguard/vgc, EasyAntiCheat, BattlEye, FACEIT, ESEA) services and processes are protected.
  Windows core, audio, network, GPU drivers, Defender and Windows Update are on a keep list too.

LIVE TRACKER AND GAP ANALYSIS
  Dashboard: "start -> now (difference)" and the distance to the goal, updated live.
  Processes page: processes, threads, handles, RAM, grouped into System/Kernel, Driver/Hardware,
  Anti-cheat and User/Other with the top programs per group and a hint which ones can be closed safely.
  Before/after report: two 12 second snapshots (processes, threads, RAM, DPC time, timer, synthetic frame loop).
  "Export report to logs" writes  %SystemDrive%\shoy\logs\report_<time>.txt
  Every change is also written to  %SystemDrive%\shoy\logs\shoy_<date>.log

TWEAKS PAGE
  Each tweak has a badge: [SAFE] [PERFORMANCE] [EXTREME] [REBOOT], a tooltip with the description and undo info,
  and the search box on top. "Overclock and boost" and the two caution tweaks (Spectre/Meltdown off, USB MSI mode)
  are never part of a profile.

LIVE HELPERS (Settings)  all off by default
  0.5 ms timer while open, standby RAM cleaner, smart background debloat (Chrome/Edge/Spotify),
  aggressive Game Boost (closes helpers while a game runs, keep list protected, boost_kill.txt / boost_keep.txt).

COLORS (Settings)  any accent color (picker or hex) and Dark / Black / Gray / Light background.

TEST AND ROLLBACK
  1. Open the Processes page, press "1. Save 'before' snapshot" (about 12 s).
  2. Dashboard -> pick a profile -> confirm. Restart once.
  3. "2. Save 'after' and compare". Look at processes, threads, Sleep(1) and the synthetic 1% low.
  4. Check input feel in your game. If anything is wrong: Dashboard -> "Full restore", restart.
  5. Emergency: Windows restore point "shoy" (System Protection), or import the .reg files from the snapshot folder.

HONEST NOTES
  * v7 is written and statically checked (XAML valid, braces balanced, every control name and profile tweak id
    exists, no duplicate ids/functions) but was NOT run on Windows by me. Test with a restore point first.
  * The tweak engine of v6 (Add-Tweak with Apply/Undo per tweak) was kept. A full rewrite into data tables
    without being able to run it would have risked breaking working tweaks. The profiles ARE data tables.
  * Not implemented: controller polling-rate overclock (needs an unsigned kernel filter driver),
    DPC latency in microseconds (needs ETW / LatencyMon), per-GPU vendor panels beyond the existing tweaks.
  * Slow work runs in a background runspace so the window does not freeze; if that cannot start,
    shoy falls back to the old in-window behaviour.
