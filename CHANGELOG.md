# Changelog

## 1.1.3 - GOG 1.6.659 Experimental (2026-12-21)

- Experimental build: also runs on GOG Skyrim AE 1.6.659.

## 1.1.2 (2026-12-19)

- Supports the GOG release of Skyrim AE (1.6.1179).

## 1.1.1 (2026-12-16)

- **Skyrim 1.7.104 doesn't need this fix.** Its AI pass takes the player's lock for writing before it reads it, and the game's lock is re-entrant for its writer, so ending the package nests instead of waiting on itself. This was found by comparing the code of both running games (`docs/TECHNICAL.md`).
- **On 1.7.104 the plugin loads and changes nothing.** It patches nothing, uses no Address Library ID, and logs `1.7.104: the game fixes this deadlock itself; nothing patched`. Declining there would have put it in SKSE's "failed to load" dialog. 1.6.1170 and 1.5.97 work exactly as in 1.1.0.
- The readme now says that on another version SKSE's own log, not the plugin's, records it as not loaded.
- Release builds go through neutral paths (`scripts/neutral-paths.ps1`), with Visual Studio 2022, from an empty build folder, using only packages already installed, and `scripts/package.ps1` refuses a DLL with a local path in it.
- The zip carries the third-party notices (`InterruptPackageDeadlockFix-THIRD_PARTY_NOTICES.txt`): CommonLibSSE-NG, and spdlog, DirectXTK and DirectXMath through it.

**Tested in game on 1.7.104:** it loads, logs the line above, patches nothing, and SKSE shows no dialog.

## 1.1.0 (released on Nexus)

- **Skyrim SE 1.5.97 support**, in the same DLL. The AI pass is `40321` there, with the same two calls under the player's read lock at `+0x172` and `+0x36A`. They were found in a running 1.5.97 game with the probe in `tools/probe` and checked against AE's layout. The same byte checks, all-or-nothing install and exact version check apply.
- The log names the function as well as the offset (`41331+0x171`, `40321+0x172`).
- The third `EndInterruptPackage` call in the same function (AE `+0x7FE`, SE `+0x848`) is deliberately left alone. It holds the actor's own read lock, not the player's (see `docs/TECHNICAL.md`).
- Unit tests for the 1.5.97 call sites.

## 1.0.1 (2026-10-11)

Licence and source only; the code is unchanged.

- Relicensed to GPL-3.0-or-later with the Modding Exception, the terms of CommonLibSSE-NG v7, which the plugin is built with. Earlier releases said MIT by mistake.
- The source is public: https://github.com/kezc7/InterruptPackageDeadlockFix
- The download includes the licence (`InterruptPackageDeadlockFix-LICENSE.txt`) and the exceptions (`InterruptPackageDeadlockFix-EXCEPTIONS.md`).

## 1.0.0 (2026-10-11)

First public release. It defers `Actor::EndInterruptPackage` at both places in the AI pass (`41331+0x171` and `+0x36F`) to the main thread, out of the player's extra-data read lock, with these safeguards:

- **Runtime check:** the plugin now runs only on Skyrim AE 1.6.1170. The check comes before `SKSE::Init`, so another runtime's Address Library is never loaded. Before this, SKSE would load it on any AE runtime, and the SE and VR loaders were accepted at query time.
- **All-or-nothing install:** both call sites are checked before either is patched. If one doesn't match, neither is patched. Deferring only the first site keeps the NPC's interrupt package in place for the rest of the AI pass, and that can lead to the second site.
- The call that gets deferred is fixed to `Actor::EndInterruptPackage`, verified at both sites, and set before patching.
- The plugin doesn't install if SKSE provides no task interface.
- **Log:** each deferral names its call site (`+0x171` / `+0x36F`). Deferred calls skipped because the NPC was deleted are logged. A mismatch prints the bytes found. The game version is logged at startup.
- The DLL's file version is set (it was `0.0.0.0`). It now declares post-629 struct use instead of "no structs".
- Unit tests for the call-site check, using the real 1.6.1170 bytes (`callsite-tests`).

## Before release

Private development builds, not published:

- **Build 2 (2026-10-07):** also defers the second `EndInterruptPackage` call in the AI pass (`41331+0x36F`). A game still froze there with 1.0.0 installed.
- **Build 1 (2026-10-06):** first version. Defers `Actor::EndInterruptPackage` at `41331+0x171` to the main thread, out of the player's extra-data read lock.
