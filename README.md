# Interrupt Package Deadlock Fix 1.1.3 - GOG 1.6.659 Experimental

An SKSE plugin that fixes a vanilla engine **freeze** (a deadlock) in Skyrim Anniversary Edition **1.6.1170**, its GOG release **1.6.1179**, and Special Edition **1.5.97**. This build also runs on the older GOG release **1.6.659**. It has mostly been seen with a follower in combat.

> **This build is experimental.** I made it for a GOG install downgraded to 1.6.659, for testing. On every other version it does exactly what 1.1.2 does; if you aren't on GOG 1.6.659, use 1.1.2. It is built for GOG 1.6.659 with SKSE 2.2.3 for GOG and Address Library for SKSE Plugins (the All in One / AE file, which has `versionlib-1-6-659-0.bin`). I checked the AI pass it patches, both call sites and the path to the freeze against the 1.6.659 `SkyrimSE.exe` on disk: the same code as 1.6.1170 and 1.6.1179, only placed differently ([docs/TECHNICAL.md](docs/TECHNICAL.md#gog-ae-16659-experimental-build)). I haven't run it in a game yet. Please send back `skse64.log` and `InterruptPackageDeadlockFix.log` from `Documents\My Games\Skyrim Special Edition GOG\SKSE\`.

> **Status:** on AE 1.6.1170, released since 1.0.0. The freeze and the fix were both traced with a debugger in a real game, and the fix has stepped in there. **SE 1.5.97 support is new in 1.1.0:** the same code was found and checked in a running 1.5.97 game, but it has had far less play there. **GOG AE 1.6.1179 support is new in 1.1.2:** the same code was found in the GOG exe, read from disk; it hasn't been played there yet. Reports from more setups are welcome. See [Known limitations](#known-limitations).

## Requirements

| | |
|---|---|
| Skyrim | **AE 1.6.1170** (Steam), **AE 1.6.1179** (GOG), **AE 1.6.659** (GOG, this experimental build only) or **SE 1.5.97** (Steam). On 1.7.104 it loads and changes nothing ([below](#requirements)). Any other runtime is refused, and the plugin changes nothing there. |
| [SKSE64](https://skse.silverlock.org/) | The build for your game: 2.2.6 for 1.6.1170, the 2.2.6 GOG build for 1.6.1179, the 2.2.3 GOG build for 1.6.659, 2.0.20 for 1.5.97. |
| [Address Library for SKSE Plugins](https://www.nexusmods.com/skyrimspecialedition/mods/32444) | The file for your game: "All in one (Anniversary Edition)" for 1.6.1170, 1.6.1179 and 1.6.659 (a version that includes `versionlib-1-6-1179-0.bin`, or `versionlib-1-6-659-0.bin` for 1.6.659), "All in one (Special Edition)" for 1.5.97. |

**Not supported:** Skyrim VR, other GOG releases, and every other runtime (1.6.640, 1.6.1130 and so on). The patched code was only checked against 1.6.1170, 1.6.1179, 1.6.659 (this build) and 1.5.97. One DLL covers all four.

**Not needed on 1.7.104.** Skyrim 1.7.104 doesn't have this freeze: the AI pass now takes the player's lock for writing before it reads it, and the game's lock lets its writer take it again, so ending the package can't wait on itself ([docs/TECHNICAL.md](docs/TECHNICAL.md#ae-17104-not-needed)). If it is installed on 1.7.104 anyway, it does nothing and causes no problem: from 1.1.1 it loads there, patches nothing, and writes `1.7.104: the game fixes this deadlock itself; nothing patched` to its log. (Declining would put it in SKSE's "failed to load" dialog, which asks the player to quit.)

## Installation

**Mod Organizer 2:** *Install a new mod from archive*, pick the downloaded zip, enable it in the left pane, and launch through SKSE (`skse64_loader.exe`).

**Vortex:** drag the zip onto the *Mods* page (or *Install From File*), enable it and deploy. Launch through SKSE.

**By hand:** copy `SKSE\Plugins\InterruptPackageDeadlockFix.dll` into `Skyrim Special Edition\Data\SKSE\Plugins\`.

There's no ESP, no MCM and no configuration. It doesn't write to your save, so it can be added or removed mid-playthrough.

## What it fixes

**In plain English:** while the game updates NPC AI on a background thread, it holds a "read" lock on the player's data. In two places it then cancels an NPC's *interrupt package* (the short behaviour an NPC switches to when something interrupts them) without letting go of that lock. Cancelling it can need to *write* the player's data, and a write has to wait until every reader has finished, including the thread that is waiting. That thread waits on itself, the main thread waits on it, and the game freezes. The picture stops, the sound may loop, and only Task Manager gets you out.

**The fix:** those two calls are redirected. The NPC's interrupt package is cancelled a moment later on the main thread, once the AI update has let go of the lock. The NPC is kept in memory until then. Nothing else is changed.

**Technical summary:** `41331` (an AI pass run on a worker thread) read-locks `PlayerCharacter+0x88` (`BSReadWriteLock`) at `+0xC8`. It then calls `Actor::EndInterruptPackage` (`37474`) at `+0x171` and `+0x36F` while still holding the lock. `37474 → 39187 → 39803 → 20164` write-locks the same lock, and `BSReadWriteLock`'s writer waits for the reader count to reach zero, so the thread waits on its own read. The plugin rewrites both `E8` calls so they queue an SKSE main-thread task, which calls `37474` with the same arguments. On GOG 1.6.1179 the IDs and offsets are 1.6.1170's. On SE 1.5.97 the same function is `40321`, with the calls at `+0x172` and `+0x36A` and `EndInterruptPackage` at `36475`. Full notes: [docs/TECHNICAL.md](docs/TECHNICAL.md).

## Safety checks

- **Runtime:** the plugin patches only 1.6.1170, 1.6.1179, 1.6.659 (this build) and 1.5.97. On 1.7.104 it loads and patches nothing. The SE loader is declined at query time for anything but 1.5.97, and VR is always declined. Other AE runtimes are declined at load, before the plugin does anything.
- **Call sites:** before anything is written, both sites must be exactly `xor edx, edx; mov rcx, rbx; call <Actor::EndInterruptPackage>`. If either one isn't (another mod got there first, or the game is different), **neither** is patched and the log says why.
- **Actor lifetime:** the NPC is held through the game's own reference count until the deferred call has run. If it has been deleted by then, the call is skipped.

## Known limitations

- **Timing:** the interrupt package now ends on the next main-thread task pass, usually within a frame, instead of immediately. For the rest of that AI pass, the game still sees the NPC in its interrupt package. This is the core trade-off of the fix. It hasn't caused visible problems so far, but it isn't vanilla timing.
- **Repeated calls:** because the package is still in place for the rest of that pass, the same NPC can occasionally be queued twice, once from each call site. Both calls then run in order on the main thread. Whether the second one is always a no-op hasn't been confirmed, so they aren't merged.
- **A new interrupt package in that window:** if an NPC gets a new interrupt package between the deferral and the main-thread call, the deferred call ends the new one. The window is about one frame.
- **Other mods hooking the same code:** a mod that patches either call site *before* this one loads makes this plugin stand down (the log says so). A mod that hooks `Actor::EndInterruptPackage` itself still works, but for these two calls its hook now runs on the main thread instead of an AI thread. No such mod is known.
- This fixes **one** specific freeze. Other freezes have other causes.

## Compatibility

- **Works alongside** other engine-fix plugins that don't touch these two calls. The author's own setup runs it with Skyrim Freeze Fix NG, which fixes a different freeze.
- **Load order** doesn't apply (it has no plugin file).
- **Save games:** nothing is serialized.

## Troubleshooting

The log is at:

```
Documents\My Games\Skyrim Special Edition\SKSE\InterruptPackageDeadlockFix.log
```

| Log says | Meaning |
|---|---|
| `1.7.104: the game fixes this deadlock itself; nothing patched` | On 1.7.104, which doesn't need the fix. Nothing is changed. |
| `installed at SkyrimSE+76C431 (41331+0x171 …)` and `… +0x36F …` (on GOG 1.6.1179: `SkyrimSE+76E661`, same IDs and offsets; on GOG 1.6.659: `SkyrimSE+712011` and `SkyrimSE+71220F`, same IDs and offsets; on 1.5.97: `40321+0x172` and `+0x36A`) | Working. Both sites are patched. |
| `41331+0x171: deferred EndInterruptPackage #N for XXXXXXXX …` | The fix stepped in (shown for the first 20, then every 100th, per site). `XXXXXXXX` is the NPC's form ID. |
| `skipped deferred EndInterruptPackage … deleted` | The NPC was deleted before the main thread got to it. This is harmless. |
| `not installed: 41331+0x… doesn't match` (or `40321+0x…`) / `doesn't go to Actor::EndInterruptPackage` | Another mod patched the same spot first. Nothing was changed. Please report the mod. |

If there is **no log at all**, check `skse64.log` in the same folder for an `InterruptPackageDeadlockFix` line. It will say whether SKSE loaded the plugin, or why it didn't. On an unsupported game version it says the plugin *reported as incompatible during load* (or was declined at query time), and the plugin changed nothing. A missing Address Library is reported there too.

**Reporting a freeze while this is installed:** please include this log, `skse64.log`, your mod list and, if you can, a full memory dump of the frozen process (Task Manager → right-click `SkyrimSE.exe` → *Create memory dump file*).

## Version history

See [CHANGELOG.md](CHANGELOG.md). 1.0.0 is the first public release; the development builds before it are listed there.

## Building

Requires Visual Studio 2022 (MSVC) and [xmake](https://xmake.io) 3.0.1+.

```
git submodule update --init --recursive
xmake f -P . -y -p windows -a x64 -m release --skyrim_ae=y --skyrim_se=y --skyrim_vr=n
xmake build -y InterruptPackageDeadlockFix
xmake build -y callsite-tests && xmake run callsite-tests
```

`pwsh -File scripts\package.ps1` (PowerShell 7) builds the plugin through neutral paths, runs the tests and writes `dist\InterruptPackageDeadlockFix-<version>.zip`. It refuses to start if a locked package isn't installed, so it never downloads.

- [docs/TECHNICAL.md](docs/TECHNICAL.md): the deadlock, the fix and its analysis

## Licence

GPL-3.0-or-later with the Modding Exception: see [LICENSE](LICENSE) and [EXCEPTIONS.md](EXCEPTIONS.md). These are the same terms as [CommonLibSSE-NG](https://github.com/alandtse/CommonLibSSE-NG), which Interrupt Package Deadlock Fix is built with. Source: https://github.com/kezc7/InterruptPackageDeadlockFix

The DLL is built with CommonLibSSE-NG 7.0.0 and, through it, spdlog, DirectXTK and DirectXMath (MIT). Their notices are in `THIRD_PARTY_NOTICES.txt`.
