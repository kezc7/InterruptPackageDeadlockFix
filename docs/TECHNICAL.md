# Interrupt Package Deadlock Fix: technical notes

Skyrim AE 1.6.1170 (`SkyrimSE.exe` 1.6.1170.0, SKSE 2.2.6). Numbers in the form `41331` are Address Library IDs. In 1.6.1170, `41331` is RVA `0x76C2C0` and `37474` is RVA `0x6745C0`.

## The deadlock

`41331` is an AI pass that runs on a worker thread. It walks a process list of actors (`[rcx+0x90]`). For each actor, it looks the actor up through its handle into a smart pointer held at `[rsp+0x20]`. It then read-locks the player's extra-data lock (`BSReadWriteLock` at `PlayerCharacter+0x88`, taken by `68233` at `+0xC3`/`+0xC8`) and compares the actor's package targets with the reference being processed (`r15`).

When the actor's interrupt package targets that reference, it calls `Actor::EndInterruptPackage(actor, false)` (`37474`) while still holding the read lock. It does this in two places:

| Call site (`E8`) | RVA | Bytes from 5 before | Path to it |
|---|---|---|---|
| `41331+0x171` | `0x76C431` | `33 D2 48 8B CB E8 8A 81 F0 FF` | the current package's target (`39848` → `39855` → handle at `+0x18`) is `r15` |
| `41331+0x36F` | `0x76C62F` | `33 D2 48 8B CB E8 8C 7F F0 FF` | a later target check (`37396`, or the package data via `29869`) matches `r15`, `37739` returns false and `29504` returns true |

Ending the package can update the player's game-only extra data: `37474 → 39187 → 39803 → 20164`. `20164` takes the player's extra-data lock for **writing** and calls `AddChange(kGameOnlyExtra)`. The `BSReadWriteLock` writer waits for the reader count to drain, and that count includes this thread's own read. The thread therefore waits on itself, the main thread waits for the AI pass, and the process hangs.

Both sites were seen in debugger snapshots of a frozen game, with a follower in combat:
- 2026-10-06: the `+0x171` path.
- 2026-10-07: the `+0x36F` path, with 1.0 (which only covered `+0x171`) installed. The stack was `41331+0x374 → 37474 → 39187 → 39803 → 20164`, waiting to write the lock it had read-locked at `41331+0xC8`.

## The fix

`SKSEPlugin_Load`:
1. Loads without patching on 1.7.104 (see "AE 1.7.104: not needed"). Refuses any other runtime than 1.6.1170, 1.6.1179 (GOG; 1.6.1170's layout, see "GOG AE 1.6.1179"), in the experimental 1.1.3 build 1.6.659 (GOG; the same layout, see "GOG AE 1.6.659") and 1.5.97 before `SKSE::Init` (which would load that runtime's Address Library). `UsesAddressLibrary` makes SKSE accept every AE runtime, as shown in SKSE's `PluginManager::checkPluginCompatibility`, so this check has to happen in the plugin. `SKSEPlugin_Query`, which only the SE and VR loaders call, accepts 1.5.97 and nothing else.
2. Checks **both** sites before writing anything. The six bytes before each call must be `33 D2 48 8B CB E8`, and each `E8`'s rel32 must resolve to `37474`. If either check fails, nothing is patched. The check is `src/CallSite.h`, unit-tested in `tests/CallSiteTests.cpp` against the bytes above.
3. Points the deferred call at `37474` (verified at both sites), then rewrites each `E8` with `SKSE::Trampoline::write_call<5>`. A 14-byte absolute-jump stub per site comes from SKSE's trampoline pool. The patch replaces exactly one 5-byte instruction, the `E8` call verified in step 2.

Each site gets its own thunk (`DeferredEndInterruptPackage<0>` / `<1>`), so the log names the site by its offset. The thunk:
- takes a `NiPointer<Actor>`. That calls `BSHandleRefObject::IncRefCount`, which is the same refcount at `actor+0x28` (masked `0x3FF`) that 41331 itself increments and decrements around this code. The actor can't be freed until the task has run and released it, and if this was the last reference, the task frees it on the main thread, as the game does elsewhere.
- queues an SKSE task (`TaskInterface::AddTask`, which is thread-safe). The task calls `37474(actor, a_skipDialogue)` on the main thread after the AI pass has released the lock.
- skips the call if the actor has been marked deleted by then.

Nothing is serialized.

## Analysis

These answers come from source review and static reading of the 1.6.1170 code around both sites. They aren't from runtime tracing, except where the debugger snapshots above say otherwise.

**ABI and calling convention.** Both sites pass `rcx = actor` and `edx = 0`. Neither reads `rax` after the call: `+0x176` is `nop; test rdi, rdi`, and `+0x374` is `jmp +0x64C`. So a `void(Actor*, bool)` replacement is correct. Volatile registers can be clobbered across any call. `rbx` (the actor) is non-volatile, and the code reloads it from `[rsp+0x20]` anyway.

**Is the `bool` preserved?** Yes. Both sites pass `false` (`xor edx, edx`), and the thunk forwards exactly what it received. CommonLib names the parameter `a_skipDialogue`. That name is a guess and doesn't affect the fix.

**Is calling 37474 on the main thread safe?** Very likely. The main thread does a large share of actor and AI work, and CommonLib's `Actor::StopAlarmOnActor` calls `EndInterruptPackage(false)` outside any AI worker. When the task runs, the AI pass is no longer holding the player's read lock, so the write in `20164` can proceed. This hasn't been proven exhaustively. See *Lock inversion* below.

**Lifetime.** This is covered above. `NiPointer` holds a real reference on the same counter the game uses, so the memory stays valid. A deleted actor is skipped. Disabled or unloaded actors are still processed, as vanilla would at the original call.

**Behavioural difference: the timing.** The package now ends on the next SKSE task pass instead of immediately. The rest of the same 41331 call still sees the actor in its interrupt package. That changes which branches 41331 takes after `+0x171` for that actor (`+0x204` onwards). Most notably, the target check that leads to `+0x36F` can now succeed for an actor whose package vanilla would already have ended. That is why install is all-or-nothing: with only `+0x171` deferred, `+0x36F` could become reachable *more* often than in vanilla while still under the lock. It is also a plausible reason the 1.0 game froze at `+0x36F`.

**Repeated deferrals for one actor.** These are possible: one from each site in the same pass, or one from each of several 41331 calls before the task queue drains. They run in order on the main thread. Vanilla's own call count per actor in this situation isn't known, and nobody has confirmed that `37474` does nothing when the actor has no interrupt package. So the plugin doesn't merge or drop repeats, because merging them could itself change behaviour. The per-site log counters make repeats visible.

**Package changes in between.** If the actor gets a *new* interrupt package between the deferral and the task, the task ends the new one. A state check (capturing the package and comparing) would need the fields `37474` actually inspects, and those haven't been checked. The window is about one frame. This is listed as a residual risk.

**Combat and follower AI.** The only effect is the timing above: an interrupt package ending up to a frame later. Combat and follower packages aren't touched directly.

**Cell transitions, loads and shutdown.** Tasks drain every frame on the main thread, so a queued call normally runs well before the player can change cells or load a save. A call queued just before a load could run against the newly loaded state, where ending the actor's current interrupt package is at worst a lost interrupt behaviour. Tasks left at exit simply never run, and the `NiPointer` they hold isn't released, which doesn't matter at process exit.

**Lock inversion on the main thread.** For the deferred call to deadlock, the main thread would have to hold a lock that a reader of the player's extra-data lock is waiting for, while waiting to write. SKSE runs tasks from its main-loop hook, outside the AI pass. The player's extra-data lock is taken for writing on the main thread routinely in vanilla, so no new ordering is introduced. This is reasoned, not proven.

**Other plugins.**
- If a plugin patches either call site *before* this one loads, the target check fails and this plugin stands down without patching anything.
- If a plugin patches a site *after* this one loads, it captures this plugin's thunk as its "original". This keeps working if it calls through.
- A plugin that detours the start of `37474` still runs, because the task calls `37474`'s address, but for these two calls it now runs on the main thread.
- A plugin that detours the start of `41331` doesn't interact with this one.
- No published plugin is known to touch either.

## SE 1.5.97

The same code exists in 1.5.97. It was found in the running game with `tools/probe`, a log-only plugin that lists every caller of `EndInterruptPackage` and the lock calls around it, and dumps the function.

| | AE 1.6.1170 | SE 1.5.97 |
|---|---|---|
| AI pass | `41331` (RVA `0x76C2C0`) | `40321` (RVA `0x6D7330`) |
| `EndInterruptPackage` | `37474` (`0x6745C0`) | `36475` (`0x5E27F0`) |
| Player singleton, then `LockForRead` | `+0xB1`, `+0xC3` (`add rcx, 0x88`) | `+0xB4`, `+0xC3` (`sub rcx, -0x80`; `BaseExtraList` is 8 bytes smaller before 1.6.629) |
| First call | `+0x171`: `33 D2 48 8B CB E8 8A 81 F0 FF` | `+0x172`: `33 D2 48 8B CB E8 49 B3 F0 FF` |
| Second call | `+0x36F`: `33 D2 48 8B CB E8 8C 7F F0 FF` | `+0x36A`: `33 D2 48 8B CB E8 51 B1 F0 FF` |
| `UnlockForRead` | `+0x503` | `+0x4E7` |

The instruction sequences around both calls match (`cmp; jne; xor edx, edx; mov rcx, rbx; call; nop; test rdi, rdi` and `test al, al; je; …; call; jmp +0x16; mov rdx, rbx; mov rcx, rsi`). The plugin picks the row for the running game. Everything else is the same.

## The third call

The function makes a third `EndInterruptPackage` call (AE `+0x7FE`, SE `+0x848`). It isn't deferred, because it isn't the same deadlock.

- **What that code does:** after the process-list loop (`allProcesses` at `ProcessLists+0x90`, under the player's read lock, released at `+0x503`), a second loop walks `ProcessLists::tempShouldMoves` (`+0x158`). For each actor in it, the loop read-locks **that actor's own** extra data (`lea rcx, [rdi+0x88]` at `+0x5F0`, `LockForRead` at `+0x5FB`), and may call `EndInterruptPackage(rdi)` at `+0x7FE`. It unlocks at `+0x87D`.
- **What ending the package writes:** `37474 → 39187(process, actor)`. `39187` reads a handle from the actor's extra data (`11725`) and passes it to `39803`. `39803` looks up the reference behind that handle and calls `20164` on it. `20164` write-locks *that* reference's extra data (`LockForWrite` on `ref+0x88`, then `AddChange(0x80000000)`). For a follower, the stored reference is the player. That is the traced freeze: the first loop holds the player's read lock.
- **So:** the third call can only wait on itself if the actor's extra data refers to the actor itself, because the only lock held then is the actor's own. Nothing points to that happening, and no freeze there has been seen. Deferring it would change vanilla timing for no demonstrated gain, so it is left alone. If a freeze is ever traced there, the same mechanism applies.

These results come from function dumps of the running game (AE: 41331, 37474, 39187, 39803, 20164; SE: 40321, 36475), read with the probe and disassembled offline.

## AE 1.7.104: not needed

1.7.104 uses 1.6.1170's Address Library IDs. On 2026-12-15 both games' decrypted code was copied from the running processes (read-only), and each function was disassembled from both copies with every call and data target named by its Address Library ID. In the 1.6.1170 copy, this fix's own two patched calls were put back to `call 37474` first.

`41331` on 1.7.104 is `0x918` bytes (1.6.1170: `0x8E8`). The difference is one change:

| | AE 1.6.1170 | AE 1.7.104 |
|---|---|---|
| Before the walk | `mov rcx,[player]; add rcx,0x88; call LockForRead` (`+0xB1`, `+0xC3`) | `mov rcx,[player]; add rcx,0x88; call LockForWrite` (`+0xB1`, `+0xC3`), **then** the same `LockForRead` (`+0xC9`, `+0xDB`) |
| After the walk | `UnlockForRead` (`+0x503`) | `UnlockForRead` (`+0x523`), then `UnlockForWrite` (`+0x532`) |
| `EndInterruptPackage` calls | `+0x171`, `+0x36F`, `+0x7FE` | `+0x191`, `+0x38F`, `+0x82E` (the same three, `0x20` and `0x30` later) |

Everything else in `41331` is the same, apart from stack slots that moved by 8 to make room for the saved lock. `39187`, `39803` and `20164` are the same instructions; `20164` still write-locks `ref+0x88`. `37474` gained one branch (`cmp r15b, 0x26`) and is otherwise the same. `LockForRead` and `LockForWrite` are the same code on both builds: if the calling thread is the writer, each only increments the count. `UnlockForRead` (`68239`) and `UnlockForWrite` (`68240`) are byte-identical on both builds (Combat Group Deadlock Fix hashes them on each): while the count isn't `0x80000001` they only decrement it, so the nested unlocks leave the outer write lock held. The comparison covered `41331` and the functions named here; on 1.6.1170 the probe found no other caller of `EndInterruptPackage` under a read lock taken just before, and that search wasn't repeated on 1.7.104.

So on 1.7.104 the AI pass is the player lock's writer for the whole walk. When ending the package reaches `20164`, its `LockForWrite` sees this thread as the writer and nests instead of waiting: the thread can't wait on itself. The freeze this plugin fixes isn't in 1.7.104, so there is nothing to patch. From 1.1.1, on 1.7.104 `SKSEPlugin_Load` doesn't call `SKSE::Init` (which would load the Address Library); it opens its own log file, writes `1.7.104: the game fixes this deadlock itself; nothing patched`, and returns `true` without patching or resolving any Address Library ID. It doesn't return `false`: SKSE 2.3 puts a plugin that declines at load in its "failed to load" dialog, which asks the player to quit. The version block is unchanged; `UsesAddressLibrary` already lets SKSE load it on 1.7.104.

## GOG AE 1.6.1179

The GOG release's `SkyrimSE.exe` (1.6.1179) has no Steam wrapper, so on 2026-12-19 its code was read from the file on disk, with IDs from Address Library's `versionlib-1-6-1179-0.bin`. That bin is not a superset of 1.6.1170's, but `41331`, `37474` and `68233` are in it. `41331` is at RVA `0x76E4F0` and `37474` at `0x6767F0`, both `0x2230` later than on 1.6.1170.

| | AE 1.6.1170 | GOG AE 1.6.1179 |
|---|---|---|
| Before the walk | `mov rcx,[player]; add rcx,0x88; call LockForRead` (`+0xB1`, `+0xC3`) | The same: `mov rcx,[403521]` at `+0xB1`, `add rcx,0x88`, `call 68233` (`LockForRead`) at `+0xC3`. No write lock first, unlike 1.7.104 |
| `EndInterruptPackage` calls | `+0x171`, `+0x36F`, `+0x7FE` | `+0x171`, `+0x36F`, `+0x7FE` |
| The two patched sites | `33 D2 48 8B CB E8 8A 81 F0 FF`, `33 D2 48 8B CB E8 8C 7F F0 FF` | The same bytes (both functions moved by the same amount), each reaching `37474` |

So the deadlock path is there on 1.6.1179, and the plugin treats it as 1.6.1170: the same layout, the same live checks of both sites before either is patched. `39187`, `39803` and `20164` were not compared on 1.6.1179: the 1.6.1170 exe on disk is encrypted, so there is no 1.6.1170 copy to compare them with offline. The write lock they reach is what makes this a deadlock; it hasn't been seen on 1.6.1179.

`SKSEPlugin_Load` compares the version SKSE reports, which on GOG is `1.6.1179.1` (packed `010649B1`; the last part is SKSE's runtime type, 1 = GOG). The version block is unchanged: `UsesAddressLibrary` already lets SKSE load the plugin there. The log's first line gives the exe's own version, `1.6.1179.0`, which also picks the Address Library file.

## GOG AE 1.6.659 (experimental build)

1.1.3 - GOG 1.6.659 Experimental is a separate build for a GOG install downgraded to 1.6.659 (`SkyrimSE.exe` file version 1.6.659.0, SHA-256 `ed933efcf099e5bbe3c3bc812f9ca67717c991a92badf34c3d6f6037f7693c9e`). It has no Steam wrapper either, so on 2026-12-21 its code was read from disk, with IDs from Address Library v13's `versionlib-1-6-659-0.bin` (416,102 entries, not a superset of 1.6.1170's). `41331` (RVA `0x711EA0`), `37474` (`0x61A2D0`), `68233` and `403521` are in it.

Because the 1.6.1179 exe is readable too, whole functions could be compared: each 1.6.659 function's rel32 calls and RIP-relative operands were pointed at the same targets' 1.6.1179 addresses (by Address Library ID, imports by name) and compared with the 1.6.1179 exe's bytes.

| | GOG AE 1.6.659 |
|---|---|
| `41331`, all `0x8E8` bytes | 1.6.1179's code, byte for byte once re-pointed (61 operands). So: `mov rcx,[403521]` at `+0xB1`, `add rcx,0x88`, `call 68233` at `+0xC3`, no write lock first; `EndInterruptPackage` calls at `+0x171`, `+0x36F`, `+0x7FE` |
| The two patched sites | `33 D2 48 8B CB E8 BA 82 F0 FF`, `33 D2 48 8B CB E8 BC 80 F0 FF`, each reaching `37474`. The setup bytes are 1.6.1170's; the rel32s differ because the two functions moved by different amounts, which the live check resolves |
| `37474` (`EndInterruptPackage`) | 1.6.1179's code except one test: 1.6.659 reads a byte at `[400269]+0xDA5` where 1.6.1179 calls an accessor (`441532`) on the same singleton. Same arguments (`rcx` the actor, `dl` the flag), and it still calls `39187` |
| `39187`, `39803`, `20164` | 1.6.1179's code, byte for byte once re-pointed |

So the path to the freeze is there on 1.6.659 as on 1.6.1170 and 1.6.1179, and the plugin treats it as 1.6.1170: the same layout, the same live checks of both sites before either is patched. It hasn't been seen there, and this build hasn't been run there.

`SKSEPlugin_Load` compares the version SKSE reports. GOG's SKSE for 1.6.659 is the 2.2.3 GOG build; by the 1.6.1179 rule (the runtime type, 1, in the last part) it is expected to report `1.6.659.1`, packed `01062931`. That SKSE build hasn't been read here: if it reports anything else, the plugin returns false before `SKSE::Init` and `skse64.log` says it was reported as incompatible during load. The version block is unchanged: `UsesAddressLibrary` already lets SKSE load the plugin there. The log's first line gives the exe's own version, `1.6.659.0`, which also picks the Address Library file. CommonLib takes its AE path for minor version 6 and loads `versionlib-1-6-659-0.bin` (format 2); the parts used here resolve no ID besides `41331` and `37474`.

## Verification status

| Kind | What |
|---|---|
| Source review | All of `src/`, plus the CommonLib parts it uses: `SKSE::Init`, `TaskInterface`, `Trampoline::write_call`, `BSHandleRefObject`. |
| Static verification | The code bytes at both sites and their callers in 1.6.1170 (above), and in GOG 1.6.1179 and (experimental build) GOG 1.6.659 from their exes on disk. SKSE 2.2.6's compatibility check (`PluginManager.cpp`). The built DLL's `SKSEPlugin_Version` block (`versionIndependence = 0x5`). |
| Probe (log-only, in game) | Every caller of `EndInterruptPackage` on AE 1.6.1170 and SE 1.5.97, with lock timelines. Only 41331 / 40321 call it under a read lock taken just before. Function dumps for the analysis above. |
| Unit tests | `callsite-tests`: all passing (AE, GOG and SE sites). |
| Debugger | The two freeze snapshots that found the freeze, taken with the development builds. |
| In game | 1.0.0 installs at both sites on 1.6.1170 (2026-10-11), and players report the freeze is gone. 1.1.0 on 1.5.97: released as an optional file on 2026-10-17. 1.1.1 on 1.7.104 (2026-12-15): loads, writes its log line, patches nothing, and SKSE shows no dialog. |
