# codex-retry

A Tcl/Expect wrapper that keeps the native Codex TUI and retries confirmed
model overload and narrowly verified transient model-transport failures through
the [App Server protocol](https://learn.chatgpt.com/docs/app-server).

Requires `codex`, `expect`, Tcllib, and tDOM 0.9.3 or newer, with the shared-server
commands available in Codex CLI 0.164.0.
On Debian/Ubuntu, install the Tcl dependencies with `sudo apt install expect tcllib tdom`.
tDOM must be available through the normal Tcl package paths. A missing or older
package stops startup before the wrapper starts the server or TUI.

To reload MCP configuration or explicitly reconnect supported STDIO servers,
run either helper without a terminal:

```sh
codex-retry reload-mcp
codex-retry reload-mcp --force
```

From the native TUI, use its shell invocation syntax directly:

```sh
!codex-retry reload-mcp
!codex-retry reload-mcp --force
```

These are shell commands, not custom native slash commands. Only the sole
optional `--force` argument is accepted. Ordinary reload requires native
`config/mcpServer/reload` support. It opens its own proxy connection, initializes
it, and waits for the matching acknowledgement. Success means configuration was
reread and refresh was **queued for all loaded threads on that server**. There is
no thread selector, and the acknowledgement does not mean every server or tool
is ready. Use `/mcp` or `/mcp verbose` in the session to inspect availability.
History and existing TUI processes remain in place; this submits no model input.
RPC errors, unsupported methods, malformed responses, disconnects and a request
left without its matching reply past a fixed internal bound return nonzero.
Cleanup closes only this command's owned processes, leaving the shared server
and other clients running.

Ordinary reload never reads or writes configuration through the config API and
never requires, adds, rotates, or removes a generation marker. Native Codex may
reuse healthy unchanged MCP connections, so replacing a binary behind a stable
command path alone does not guarantee reconnection.

`--force` requires native `config/read`, version-checked `config/batchWrite`,
thread metadata and thread-scoped `mcpServerStatus/list` support (API target:
CLI 0.166.0). It creates or rotates `CODEX_RETRY_MCP_GENERATION` in each selected
server's environment, using one atomic batch against the native user-layer
version. It changes only those environment entries and explicitly leaves runtime
settings reload disabled. A configuration conflict fails without an overwrite
retry. All unrelated environment entries, commands, arguments, credentials,
permission/model settings, disabled servers, and HTTP servers are preserved.
Native defaults and timeout normalization are accounted for; standard per-tool
approval and output limits and other untouched native settings are preserved.

The supported scope is deliberately narrow: complete enabled local STDIO
definitions supplied solely by one writable base user configuration layer, with
server names containing only ASCII letters, digits, `_` or `-`. Selected
definitions must match effective typed configuration and origin metadata, also
when resolved from each captured thread's directory. Project, CLI/session,
plugin, managed, profile, overridden or ambiguous STDIO definitions are refused;
no partial user-layer definition is manufactured. Generation inheritance through
`env_vars` is unsupported. Missing markers are valid. Unsupported setting shapes,
no eligible servers, or no loaded verification targets fail before any write.
An initially failed or pending connection can be reconnected when its
configuration is eligible; it still has to pass the post-refresh readiness
checks below.

Force then requests the same **server-wide** refresh. It verifies every selected
server in every thread captured from the fully paginated loaded-thread list.
Thread-scoped native runtime status must be `connected`, with initialized server
metadata and a successful tool catalog; RPC acceptance, a cached catalog alone,
or elapsed time does not establish readiness. Native runtime status may be
unavailable while configuration refresh is pending. Pending status gets at most
20 observations separated by 100 ms; pagination is also bounded.
Missing status, failed/cancelled initialization, authentication requirements,
thread disappearance, malformed metadata, disconnection, or a request without
its reply return nonzero. Newly loaded threads are outside the captured
verification scope, although they are subject to the global refresh. A
readiness receipt describes native connection/catalog verification, not proof
of an arbitrary binary's identity. The private regression independently checks
its fake server's version.

Force completes only when every captured thread/server pair is verified. There
is no overall time limit: each request must get its own matching reply within
the fixed internal bound, so a large healthy setup can take longer in total.
Silence, notifications, replies to other requests, or a partially received frame
never extend that bound; the command then fails and names only the stalled phase
and method, never identifiers, server or thread names, values or paths.

If a generation write was published, or its outcome became uncertain before a
later failure, the diagnostic says so and readiness remains unverified. The
marker may remain in configuration; the helper makes no broad rollback attempt.
Ordinary reload continues working with that marker unchanged. Force submits no
model input and preserves loaded threads, history, and native asynchronous work.

The helper runs only `codex app-server proxy`, preserving native environment-based
server selection; it does not explicitly start or restart a daemon. With CLI
0.166.0, a proxy pointed at a missing private socket failed without starting a
server. Default socket selection and any native startup behavior belong to the
installed CLI; an attachment failure is reported rather than retried.

Run the wrapper with interactive Codex arguments:

```sh
./codex-retry
./codex-retry --cd "/path/to/my project"
./codex-retry --yolo
./codex-retry resume --last
./codex-retry resume SESSION_ID --yolo
./codex-retry resume --last --yolo
./codex-retry --yolo resume SESSION_ID
./codex-retry resume SESSION_ID --dangerously-bypass-approvals-and-sandbox
```

For interactive launches, the wrapper runs the idempotent
`codex app-server daemon start`, then attaches with an owned
`codex app-server proxy` byte tunnel. Tcllib speaks WebSocket
through that pipe to the control socket. Codex selects the shared
control socket, so sessions already loaded by ordinary Codex keep their ID and
history. A cold launch starts that same shared server. Startup or attachment
failure is reported without falling back to an independent writer. JSON-RPC
traffic from the main TUI passes through the retry engine and an authenticated
loopback WebSocket endpoint. The native in-session `/resume` picker can list,
search and select saved sessions. Each temporary picker connection initializes
through its own owned proxy bridge to the same shared server; closing the picker
or losing its bridge keeps the main TUI connected. Picker metadata does not
affect the main TUI's retries, launch permissions or selected-session exit advice.
Selecting a session still uses the native TUI's normal session handoff.
Recovery decisions use structured events exclusively. By default, only the
overload/transport retry below is enabled; the optional recovery modes submit a new
`continue` turn only when explicitly configured.
Terminal input/output, window resizing, and TUI exit status pass through.
`Ctrl+C` stays under native TUI control. While a turn is running, each press
interrupts it. Otherwise a press clears a draft or closes an open prompt, and
with nothing to clear it quits Codex; `/quit`, `/exit` and `Ctrl+D` in an empty
composer quit as well. If Ctrl+C arrives as `SIGINT`, the wrapper forwards a
Ctrl+C keystroke to the TUI. Before the TUI starts, `SIGINT` cancels startup;
`SIGTERM` and `SIGHUP` still close the wrapper. Offline checks interrupt a
running fake turn and quit with a second press, in raw and signal-generating
terminal modes, also after a failed in-session `reload-mcp --force`. A report of
Ctrl+C not closing a real session remains unreproduced; native `/quit` is the
alternative. If wrapper input closes, it disconnects and drains the TUI's final
output before reaping the child and restoring the terminal.

`Ctrl+Z` suspends Codex together with `codex-retry` and returns the terminal to
your shell in its original mode; `fg` resumes the same session. The shared
server, its connections and background work keep running meanwhile. Without
job control, the stop is discarded as it is for native Codex, which redraws and
continues. An external editor that keeps the terminal in line mode receives
Ctrl+Z as ordinary input.

JSON decoding uses tDOM's public `dom parse -json -jsonroot`, `documentElement`,
`jsonType`, `childNodes`, `nodeName` and `nodeValue` APIs, available in 0.9.3;
newer conversion helpers are not required. The adapter preserves Huddle types
and number spellings, rejects duplicate decoded member names at every depth,
requires a complete document, and deletes each temporary DOM even on rejection.
Tcllib still provides WebSocket framing, Huddle containers and JSON writing.
Unrelated two-field replies skip Huddle conversion after complete-document
parsing and recursive duplicate checks through the same typed nodes.
Backend `item/started` and `item/completed` notifications whose item has a
string type other than `userMessage` keep only that item `type` for routing.
After the whole document is validated, the other item members are deleted
from the temporary DOM with the public node `delete` method. This avoids
building Huddle values and the plain Tcl routing copy of tool results and
other opaque item bodies. Complete-document parsing, strict validation
(complete document, scalar types, number spellings and recursive
decoded-duplicate checks, including in omitted payloads) and DOM deletion
still run synchronously. User messages, turn snapshots, responses, settings,
goals and failure classifier inputs are still converted in full.
Validated messages pass through with their original JSON unless the wrapper
changes them, such as the launch permission or directory adjustments.

Local synthetic characterization on Ubuntu tDOM 0.9.3 measured a
1.85-million-character document at about 3.2 ms for parsing and Huddle conversion,
compared with about 1919 ms for the previous strict decoder. An escaped-string
fixture measured about 1.5 ms versus 655 ms, and 5000 objects took about 86 ms
including conversion. A synthetic 3.81 MB `item/completed` notification with
a nested tool result took about 3.2 s to decode and copy before item
projection. A similar 3.78 MB fixture measured about 3.0 to 3.6 s with full
conversion and about 0.4 to 0.5 s with projection on the same machine.
These are local measurements, not portable timing promises or a profile
proving the cause of every live input stall. Parsing, validation and the
remaining conversion share the terminal's event loop: frames up to the
128 MiB limit, large turn snapshots or large responses can still delay
input, and Tcllib reads each frame synchronously. Native App Server 0.166.0
limits each connection's outbound queue by message count, without a byte
budget; this wrapper change neither fixes nor explains native memory growth.
Offline fake-Codex PTY checks cover keyboard echo during multi-megabyte
traffic, including a dense item notification, exact forwarding and cleanup.
Dependency and source changes apply to new wrapper processes. Installing tDOM
does not update interpreters or sessions that are already running.
WebSocket messages are bounded to 128 MiB, matching the native Codex
remote client, so large session histories can pass through the wrapper.
A primary backend disconnect cancels all pending retries and automatic recovery,
retires the lost bridge and connection state, and keeps the private endpoint and
native TUI alive. The wrapper pings the primary proxy connection every 30
seconds, so a replaced shared daemon is noticed without user input. The native
client's reconnect attempts open fresh owned proxy bridges; the wrapper adds no
reconnect loop. Temporary picker connections remain isolated, including when a
picker reconnects first. Only a real thread activation selects the replacement
primary connection. Reattachment forwards native requests and preserves native
settings; it never replays interrupted work, submits `continue`, resumes a goal,
or consumes an account reset. Fresh manually submitted work remains eligible for
the structured retry rules below.

If a replacement remains unavailable, the TUI retains its draft, keyboard control
and ordinary exit behavior. Exit diagnostics report an unrestored connection and
offer the last verified session's resume command. A disconnect before launch
YOLO permissions are confirmed still stops the launch with an error.
Guarded permission failures and invalid primary JSON or WebSocket protocol
still stop the wrapper.

Background app-server diagnostics are kept out of the interactive terminal.
After the TUI exits and releases the terminal, the wrapper prints them to stderr
with a diagnostic heading. Only the latest 64 KiB are retained in memory; a
truncation notice appears when earlier output was discarded. Startup failures
are reported directly if no TUI launched. No diagnostic log is saved to disk.

Closing Retry disconnects its client; the shared server, sessions and background
work may continue, including when Retry started the server. Cleanup terminates
only the owned TUI and stdio bridges, including temporary picker connections.
Terminal attributes and mouse reporting are restored before exit advice or
diagnostics, including failed and interrupted exits. An adapter buffers at most
16 KiB of the possible native exit epilogue after terminal release, replacing
reconnect/stop commands that target the expired wrapper endpoint. Live terminal
content and token usage remain intact.
The final output offers one
copyable wrapper command for the last successfully selected session, for example:

```sh
codex-retry resume 01900000-0000-7000-8000-000000000001 --yolo
```

The command uses the installed launcher when available, otherwise its absolute
path, with shell quoting so it also works outside this checkout. Explicit launch
YOLO is retained only while confirmed permissions still apply; manual permission
changes stop it from being carried forward. The session ID comes only from a
correlated successful App Server reply, never terminal text or saved history. If
later activity makes the current selection ambiguous, a recognized native exit
footer that names exactly the last verified session, unless it was archived or
deleted, keeps that ID; this fallback omits `--yolo`. Otherwise the command opens
the `resume` picker instead of inventing a session ID. You can also open that
picker yourself with `codex-retry resume` (or the absolute launcher path shown
at exit).

`CODEX_RETRY_TOKEN` names a temporary environment variable available to the child
TUI, not a token value to paste into the command. It is not exported back to
your shell, and displaying its value would not restore the closed wrapper endpoint.

## Arguments and compatibility

Interactive launches, including `resume`, `fork` and their `--last` forms,
default to the physical directory where you run the wrapper, even when the
shared server started elsewhere. The wrapper supplies native `--cd` for that
default; an explicit `--cd` (`-C`) takes precedence, even if it names the launch
directory. Startup session lists use that directory scope. Resume/fork activation
requests clear only the matching wrapper default so saved session roots survive.

After a correlated successful activation, directory-filtered native session
lists follow the acknowledged effective directory, including temporary pickers
and reconnection. Until a valid directory is acknowledged, the last scope stays
in effect (initially the launch directory). Native All, `--all`, and deliberately
unfiltered requests with absent/null directory scope remain unfiltered. Explicit
directory overrides retain native behavior.

For interactive launches, the wrapper forwards your arguments to the native
Codex TUI, preserving quoted values, ordering, and argument boundaries, with that
launch default and the explicit YOLO exception below.
This includes options such as
`--model` (`-m`), `--cd` (`-C`), `--profile` (`-p`), `--ask-for-approval` (`-a`),
`--sandbox` (`-s`), `--image` (`-i`), and `--no-alt-screen`. The installed Codex
version decides which options are valid in remote mode and how they take effect.
Forwarding alone does not guarantee the same behavior as a regular local Codex
session.

- `-c`/`--config`, `--enable`, and `--disable` are also passed to app-server.
  They are supplied to shared-server startup and the bridge as well as the TUI.
  They do not reconfigure an already-running daemon; the server decides effective
  settings. Other options go to the TUI. A `--` separator stops the wrapper's
  option scan, so arguments after it are forwarded to the TUI without being
  interpreted or copied to app-server.
- `--remote` and `--remote-auth-token-env` are reserved for the wrapper's private
  connection. Supplying either option before `--`, including its `=value` form,
  is rejected.
- `--no-daemon` cannot be combined with the remote mode used by this wrapper.
  See the [Codex CLI reference](https://learn.chatgpt.com/docs/cli/reference).
- For fresh interactive launches and interactive `resume`, the wrapper consumes
  explicit `--yolo` or `--dangerously-bypass-approvals-and-sandbox`, including
  either side of `resume`. Codex CLI 0.164.0 retains launch permission overrides
  and rejects later native `/resume` selection before sending a resume RPC.
  The wrapper instead requests `approvalPolicy: "never"` and
  `sandbox: "danger-full-access"` on the intended startup `thread/start` or
  `thread/resume` RPC: commands run without approvals or the Codex sandbox.
  Prompts and option values containing either spelling are preserved; `--` ends
  flag recognition. Launches without these explicit flags retain native behavior.
- Explicit YOLO retains native conflicts with `-a`/`--ask-for-approval` and
  `--approve-for-me` (alias `--not-so-yolo`). A non-null named `permissions`
  profile on the startup RPC is also incompatible with the requested sandbox;
  the wrapper rejects it rather than removing it. Other arguments and config
  overrides remain available for native or server validation.
- The server decides the effective permissions. Before allowing work, the wrapper
  verifies the correlated response's request ID, approval policy, sandbox and a
  nonempty thread ID. A resume must return exactly the requested thread ID;
  a fresh start establishes its identity from the reply. Confirmed responses
  and profile provenance pass through unchanged.
  A server rejection, malformed acknowledgement, permission mismatch, or premature
  work request stops the guarded launch with an error. Native RPC errors are
  forwarded and their messages included in the wrapper's failure guidance.
  The launch override applies once to the intended startup activation. Manual
  thread changes cancel it; changes during verification stop the launch. After confirmation,
  subsequent manual permission changes, native `/resume` selections and reconnects
  remain native-owned, including saved session permissions and directories.
  The wrapper never reapplies launch YOLO after a manual change.
- Other permission flags and inline permission configuration remain subject to
  native limitations. In particular, inline `approval_policy` or `sandbox_mode`
  overrides can still trigger the native remote-resume rejection; translating
  YOLO to inline config would not avoid it. The explicit-flag fix applies to new
  wrapper processes and does not change an already-running TUI.
- This tool is intended for interactive sessions, including `resume --last`.
  Non-interactive commands such as `exec`, `review`, `login`, and `mcp` are
  outside its supported scope. Run them directly with `codex`, for example
  `codex exec "Review the changes"`.

Offline fixtures and fake Codex PTY checks cover startup permissions, config and
input forwarding, shared-server attachment and ownership, cold startup, terminal
restoration, and failure without model work. Native connection checks block
inference and cover TUI initialization and both native and wrapped exits using
synthetic history, live lookalikes, token totals, terminal restoration and cleanup.
They inspect outbound session creation for fresh and explicit launch directories
and protect saved directories during native picker selection and reconnection,
including a fresh explicit-YOLO launch with verified startup rights followed by
selection of an unloaded synthetic saved session with native permissions.
The wrapped native fixture also replaces a synthetic server connection and checks
reauthentication, repeated initialization, same-session resume and draft retention,
with every work request rejected before execution. It suspends and resumes the
native TUI without job control and clears a draft with Ctrl+C before exiting.
Fake PTY checks cover Ctrl+Z under a job-control shell and without one; a
signal-free check covers handoffs that must not proceed or whose stop fails.
These checks do not verify real stored-session resume behavior or cover every
Codex flag or subcommand. App Server is experimental, so check compatibility when
upgrading Codex.

## Retry behavior

A retry requires this client's acknowledged `turn/start` and a matching
thread/turn `turn/completed` with `status: "failed"`. Qualified failures are
`error.codexErrorInfo: "serverOverloaded"` and these narrow transport mappings:

- An object `codexErrorInfo` with exactly one of `responseStreamConnectionFailed`,
  `responseStreamDisconnected`, `responseTooManyFailedAttempts` or
  `httpConnectionFailed`. Its payload must be an object containing only optional
  `httpStatusCode`: absent, null, or integer 408, 429, 500, 502, 503 or 504.
  Permanent HTTP failures (including 401), string/fractional statuses, mixed
  discriminators and unknown shapes are excluded. Plain string spellings of
  these object variants are excluded too.
- CLI 0.164.0's string `codexErrorInfo: "other"` with exactly one of these JSON
  `error.message` values:
  `stream disconnected before completion: stream closed before response.completed`
  or `stream disconnected before completion: websocket closed by server before response.completed`.
  Additional details and misalignment metadata must be absent or null.
  Unknown error fields and non-null metadata also exclude transport recovery.
  Similar text, generic `other`, and policy/auth/request/limit codes cannot
  establish this mapping.

Native internal retries run first. Error notifications, either value of
`willRetry`, reconnect banners, retry counts and elapsed time never authorize
wrapper work. A running turn or native retry that later succeeds needs no
follow-up. This model-stream recovery does not change the proxy/TUI disconnect
contract: losing that connection still cancels pending work. With
`auto_continue_after_stop`, the daemon-recovery successor (`rootTurnId`) of a
running owned turn can still be adopted, once and only through the reattached
TUI's accepted resume of that thread or its first turns page after it.

Before observable progress, recovery reuses the original input and settings with
a fresh request ID, even when both recovery flags are false. This starts
a new turn in the same thread; it does not rewind history or roll back effects.

Retries wait 5, 10, 20, 40 seconds, and so on, capped at 30 minutes, without
jitter or an attempt limit. Mixed overload/transport failures retain the same
accumulated delay. Success or fresh manual work resets it. Duplicate and stale
events do not schedule extra retries. New submitted input, steering, interruption,
thread switching, account/auth changes, and disconnection cancel a pending retry.
Steering that this client submits into its own running turn still blocks
original-input replay, but it keeps the accumulated backoff and opt-in follow-up
eligibility (see Optional recovery).
Native read/unread acknowledgements (`thread/readState/update`) only change inbox
metadata and preserve pending retries and opt-in recovery, including after tool
progress. They do not authorize recovery or acknowledge a model request.
Typed `thread/name/set` requests likewise change only the display name.

Native 0.165 inline turn settings can emit `thread/settings/updated` before the
start acknowledgement. The wrapper preserves a settings application only when
its typed effective values match the selected thread's activation baseline and
this client's pending or acknowledged turn request, including native collaboration
preset resolution. Repeated echoes preserve the timer; they never acknowledge
work. Unproven, malformed or changed settings and manual settings RPCs still
cancel recovery.

Native title helpers remain background work only when `thread/start` explicitly
sets string `threadSource: "thread_title"` and boolean `ephemeral: true`, after
foreground activation, with correlated request and thread IDs. Their work,
completion and cleanup preserve foreground ownership, goal provenance, backoff
and exit advice. Prompts, schemas and terminal text do not identify helpers.
Other activations and thread switches retain normal cancellation behavior;
helpers cannot bypass startup permission verification.

Goal usage and lifecycle notifications with status `active` or `blocked` can
also preserve eligibility. The wrapper requires a known goal snapshot from a
correlated native `thread/goal/get` reply, unchanged thread and creation identity,
objective and typed token budget, and accounting that has not moved backwards.
A notification's string `turnId` must match the owned turn. Native automatic
stalls instead require this client's `thread/goal/set` with
`origin: "automatic"` and `status: "blocked"`, a successful same-goal reply with
the matching typed request ID, then an exact matching notification whose
`turnId` is null or absent. Null or omitted objective/budget mutation fields mean
unchanged. Duplicate matching notifications preserve the existing timer.
Native goal requests, replies and notifications pass through unchanged.

The goal snapshot can arrive during activation before manual work and survives
ordinary retry resets. Request provenance expires on new work or context changes;
all goal tracking is bounded and in memory, and is cleared on disconnection.
Manual goal changes, pause/clear, changed identity, objective or budget, and
`paused`, `usageLimited`, `budgetLimited` or `complete` notifications cancel recovery.
Correlated goal reads also cancel on stopped or changed goals, including when
owned accounting arrives before the read reply, with one historical exception:
a validated already-complete goal read while idle, before fresh manual work,
can be read again unchanged during that task and its recovery chain. Only an
exact matching correlated native `thread/goal/get` reply preserves eligibility,
including unchanged timestamps, identity, objective, budget and accounting.
It preserves the existing timer and accumulated backoff. A completed goal first
read during work, a read still pending when work starts, or work already live
at attachment cannot establish this history. Real context changes and
disconnection clear it, including pending reads. Native activity outside the
owned fresh task expires history even if the thread later becomes idle. This
includes tool or hook progress received without a preceding `turn/started`.
Detected changed input, an additional user item or a mismatched native client
identity also expires history; matching echoes and stale events preserve it.
An acknowledgement that disproves provisional turn ownership also expires it.
Thread-level active status before acknowledgement is provisional activity too.
Rejection, invalid protocol data or discarding ownership while that activity is
still unresolved expires history. Resets without intervening activity preserve
the baseline.
A rejected acknowledgement cannot establish ownership for later activity.
If a turn completes, is interrupted, or has an unqualified failure before its start
acknowledgement, discarding its unresolved ownership tracker expires historical
goal provenance. Even a later matching acknowledgement then needs a new
validated idle goal read before subsequent fresh work can use that history.
Completed-goal notifications and native mutations still cancel; historical
metadata cannot authorize automatic goal revival.
Stale completions from older turns preserve pending metadata correlation.
Goal updates with unknown baselines, foreign/stale IDs or ambiguous provenance cancel it:
an unscoped notification before its acknowledgement cannot prove automatic
origin. An automatic mutation still unresolved when backoff expires cancels
recovery. Goal metadata never acknowledges model work, enables a recovery flag
or creates recovery without the qualifying completed failure. The wrapper sends
no goal-resume API call and cannot resume an external Agent Runner run.

Conflicting activity in the same thread from another client also cancels replay,
including settings changes, a different live turn, and additional or changed
user messages in our turn. Duplicate notifications of our original input remain
eligible. Foreign responses cannot acknowledge our work.

Automatic replay stops after model output, non-user item activity (including
tool execution and automatic context compaction), MCP elicitation requests, or
hook activity, including early events and start snapshots. Correlated legacy
`thread/compacted` notifications also count as progress and preserve ownership
for opt-in recovery after a later qualified failure. Manual compaction cancels
recovery. Hooks and MCP elicitation without a turn ID conservatively block replay
in the active thread.
Other failures and ambiguous request rejections require manual recovery.
The default behavior covers qualified failures before observable progress; it is
not a general transaction recovery mechanism.
To continue after a qualified overload/transport failure following model/tool/hook
progress, enable `auto_continue_after_stop` below. This submits a new `continue`
turn using the same exponential delay, rather than replaying the original request.

## Optional recovery

The wrapper reads `$XDG_CONFIG_HOME/codex-retry/config.json` once at startup.
If `XDG_CONFIG_HOME` is unset, empty or relative, it uses
`$HOME/.config/codex-retry/config.json`. Both flags default to `false`:

```json
{
  "auto_reset_limit": false,
  "auto_continue_after_stop": false
}
```

Copy [config.example.json](config.example.json) to the configuration path above.
For the default location, run from the repository directory:

```sh
mkdir -p "$HOME/.config/codex-retry"
cp -i config.example.json "$HOME/.config/codex-retry/config.json"
```

Set either flag to the JSON boolean `true` to enable it. Missing files or keys
retain the defaults. Unreadable, malformed, oversized or non-object files, or
incorrectly typed flags such as `"true"`, disable both modes with a warning.
Unknown keys are ignored. Configuration is data, never Tcl or shell code;
there are no additional wrapper command-line flags, profiles or saved recovery
state. Native Codex argument forwarding remains as described above.

`auto_reset_limit` handles an acknowledged, failed turn with the typed error
`usageLimitExceeded`. It reads fresh account limits and requires confirmed
OpenAI provider provenance, an identified account and relevant ordinary quota,
`ordinaryUsageAllowed: false`, `rateLimitReachedType: "rate_limit_reached"`,
and `spendControlReached: false`. The default `codex` quota is supported;
other quota aliases require an exact effective-model match. Missing provenance,
transient throttling (`rateLimitExceeded`), session budgets and spend controls
do not authorize redemption.

The authoritative `rateLimitResetCredits.availableCount` must be positive.
Missing or null availability means unknown; zero means no earned resets.
A positive count works even when credit details are null or empty. A credit ID
is supplied only when an available Codex reset is identified in that read.
For each distinct failure, the wrapper sends one redemption with a fresh logical
idempotency key that remains stable for that incident. It never retries an
ambiguous redemption or purchases credits, and never emails
workspace owners. Account requests time out after 10 seconds with a warning;
the server may already have processed a timed-out redemption.

After `reset` or `alreadyRedeemed`, a full limits read must identify the same
account and quota, explicitly allow ordinary usage, and confirm no reached
rate limit or spend control. Percentages, reset timestamps and sparse
`account/rateLimits/updated` notifications cannot establish recovery. Verified
recovery starts a new same-thread turn with exactly `continue`, independently
of the second flag. Unsupported APIs, unknown or unavailable resets,
`nothingToReset`, `noCredit`, failed verification and unchanged exhausted
limits warn and leave work stopped. A limit change before redemption cancels
it. For each redemption, updates can cause at most one additional full
verification read. Further changes warn and leave work stopped, without another
redemption.

`auto_continue_after_stop` handles the confirmed native content stop represented
by `cyberPolicy` in CLI 0.163.0 and qualified overload/transport failures after
observable progress. It requires this client's acknowledged `turn/start`, or
the adopted daemon-recovery successor of that running turn after a lost
connection, and a matching `turn/completed` with `status: "failed"` and either the exact string
`error.codexErrorInfo: "cyberPolicy"` or the typed transport/overload mapping above.
This client's verified steering of that running turn keeps eligibility: a
`turn/steer` with the tracked `expectedTurnId`, or a `turn/start` into that turn,
sent with fresh request and `clientUserMessageId` IDs, whose own distinct echoed
item matches before the stop. Unechoed, foreign or late steering still cancels.
The wrapper forwards the native failure, then submits exactly the plain ASCII
user text `continue` as one new turn in the same thread. Content stops continue immediately;
overload/transport follow-ups wait 5, 10, 20 seconds, and so on up to 30 minutes,
without an attempt limit. Mixed qualified failures retain the delay even when
a new `continue` is needed; success or manual new work resets it. Before progress,
qualified failures keep the original-input replay behavior regardless of this flag.
With this flag disabled, progressed work remains stopped.
Generic refusal text, unverified `other`, `misalignmentPolicyViolation`, transient
safety buffering, opaque moderation metadata, error notifications alone and successful
completion do not trigger it. Other CLI versions or stop types require a verified
protocol mapping; there is no terminal-text fallback.

Both modes preserve native history and restrictions and retain the turn's
settings. Earlier tool effects remain in place. Only the neutral follow-up is
submitted, without replaying original input, attachments, tool outputs or
additional context. This automates a manual follow-up; it does not diagnose
false positives or override native restriction decisions.

Each distinct qualifying failure can recover, including failures of automatic
continuations. There is no per-chain or total-attempt cap, and the modes have
no shared allowance. Each usage-limit incident requires fresh eligibility and
verification with an available earned reset. Duplicate or stale events cannot
repeat a continuation or redemption for the same failure. Overload/transport retries
before progress retain their original input, settings and backoff. IDs,
ownership and ordering must be unambiguous.
Pre-existing active work reported by activation/history snapshots or
thread-status events cannot be claimed as this client's newly started turn.
Metadata reads preserve recovery eligibility without changing the selected thread.
Manual turn/thread changes other than that verified steering, settings or goal
changes, conflicting same-thread activity, account changes and disconnection
cancel pending recovery, including overload/transport retries of its automatic
continuation. Adoption after disconnection requires the reattach resume reply,
the reattached TUI's first turns page of that thread after it, or a later
`turn/started`, to show a single consistent successor rooted in the owned turn.
The owned turn's expected `interrupted` completion preserves the
handoff, and metadata reads keep it as before. The owned turn reaching
`completed` or `failed` drops it, as do unechoed steering, user input,
conflicting same-thread activity or invalidations, manual requests, account
changes, rejected resumes and a second loss. Late progress, including new or
changed work in repeated terminal snapshots, also cancels queued recovery.
Native warnings appear through the typed warning notification; if delivery is
unavailable, the existing bounded diagnostics show them after the TUI releases
the terminal.

Run the native checks with `python3 tests/native.test.py`. They require the
installed native Codex CLI and the Tcl dependencies listed above, use private
test environments, and block model, tool and hook work before execution.

Run the offline checks with `tclsh tests/retry.test.tcl`. They use structured
event fixtures, controlled timers, and a fake backend without model calls or
waiting through backoff. Fixtures cover opt-in configuration, reset eligibility
and verification, repeated and mixed-mode continuation, deduplication and
cancellation, plus warnings and responsive input through fake PTYs.
Goal fixtures reproduce controlled event sequences and cancellation boundaries;
they do not replay a historical session stream or exercise live model inference.
Offline replay reproduces the unchanged historical-goal read canceling eligible
recovery in the earlier runtime. Without the full event stream, this does not
establish the cause of a reported missed recovery; a `Goal achieved` label alone
does not establish completion of a fresh request. Source updates affect future
wrapper processes, not an already-running process or its stopped session.

Project guidance lives in `AGENTS.md` and `.agents/skills/`; `CLAUDE.md` and
`.claude/skills` are relative symlinks to those canonical files.
