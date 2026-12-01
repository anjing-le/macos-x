# Quiet download, explicit installation

macos-x keeps Sparkle 2.10.0 scheduling, signed-feed verification, architecture
routing and installation. Existing automatic-check preferences remain authoritative.
`SUAllowsAutomaticUpdates` and `SUAutomaticallyUpdate` stay false. No network
observer, timer or permanent helper is added.

## Before the user clicks

Sparkle verifies the feed and selects a compatible update. The driver replies
`.dismiss`, ending that engine session without downloading, extracting or starting
an installer. A separate ephemeral URLSession downloads only the selected ZIP.
A utility queue verifies its exact advertised length and Ed25519 signature against
the app's existing public key with CryptoKit. Archives are capped at 256 MiB;
feed candidates at 512 KiB. Cookies and credential storage are disabled; production
requests and redirects require HTTPS without URL credentials.

Only a verified ZIP makes the circular update arrow visible. Checking, downloading
and verification remain silent for automatic checks. Manual checks show cancellable
progress and errors. Cache files use a private directory and hashed filenames;
cleanup retains filenames within that directory, avoiding macOS /var versus
/private/var URL alias differences. Signature validation runs off the main thread.

The cache also stores an opaque copy of the original signed feed. It is not trusted
or parsed by the cache as metadata. Sparkle must verify those original XML bytes
again after a click. If fetching that copy fails, a valid ZIP can still be ready;
installation then requires a fresh successful HTTPS feed check.

No Sparkle installer is prepared in this phase. Ordinary quit and force-quit therefore
cannot turn background readiness into installation. An inherited prepared installer
from an earlier client is cancelled with `.skip` and the ZIP is cached afresh.
Legacy cancellation drains the engine callback before normal termination, with a
30-second bound that refuses quit rather than installing without consent.

## One explicit update action

Header, context menu and application menu expose the target version and restart
meaning. While a menu is tracked, its wording and click intent are frozen. A changed
state is disabled until reopening; a queued old check cannot authorize an unseen
ready version. The click is single-use and checks active work before proceeding.

Immediately before handoff, reverify the cached ZIP off the main thread. If missing
or damaged, fetch and verify it again under the same exact target approval. A
short-lived relay bound only to 127.0.0.1 serves that ZIP and optional signed feed
under random token routes. It accepts only the two selected files, bounded HTTP
headers and GET/HEAD requests; data streams in 64 KiB chunks with backpressure.
There is no relay while merely downloading or ready. The relay closes after the
framework download, error or quit. Only `NSAllowsLocalNetworking` is enabled in the
host ATS configuration; arbitrary internet HTTP loads remain disabled.

Public Sparkle delegates select the cached signed feed and rewrite the exact
approved archive request to the relay. Sparkle revalidates feed and archive,
extracts and prepares its installer. Its ready callback continues the existing
approval automatically; it does not ask the user to confirm a second time. A new
target or changed archive cannot inherit approval. Handoff errors invalidate the
cached feed candidate; retry rechecks the canonical HTTPS feed.

Before handoff persist one advisory expected-build receipt. Only a later process
actually running that build or newer clears it. Relaunching the old version offers
a check/retry action, never false cached readiness. A receipt does not carry
installation authorization across processes.

## Work and termination protection

Restart checks recording/saving, capture acquisition/editing and unsaved pins,
file operations, and incoming/outgoing transfers. Hidden pins are also unsaved
in-memory content. An idle paired connection does not block restart. AppKit checks
again when the installer requests termination, covering work started after the
initial click; a refused quit can retry the existing installer.

Cleanup is single-flight and replies once, after the AppKit delegate has returned
`terminateLater`. Quit commands enter through RunLoop rather than a main-dispatch
block so AppKit's nested wait cannot block the same queue needed for cleanup.
The old process acknowledges installation without reading its replaced bundle or
claiming that it observed a successful new-process launch.

## Verification boundary

- Injected engine/UI tests cover download-only discovery, explicit cached handoff,
  guarded retries, legacy cancellation, advisory receipts, stale menu intent and
  duplicate/synchronous termination callbacks.
- Offscreen native UI tests cover circular ready actions, hidden background states,
  target version tooltips and both languages.
- Real Sparkle fixtures use ephemeral private identities, keys, signed feed and ZIP.
  Ordinary quit and SIGKILL after cache readiness leave the private app at version 1.
  Explicit handoff uses the production cache/relay, downloads ZIP from the origin
  exactly once and reaches real installer readiness, then deliberately blocks and
  cancels installation. A tampered ZIP must fail verification before readiness.
  Fixtures never display windows, touch installed apps, use product keys or run
  real network discovery.
- Both native CI runners repeat these and the existing suite. Package/public OTA
  verification separately checks feed signatures, bytes, native architectures and
  identity continuity. User installation/relaunch and permission preservation are
  user acceptance checks.

The first upgrade into this version runs through the previous client's updater.
The new flow applies after that upgrade, when a subsequent update is available.

## 0.0.174 termination and process ownership

A private native reproduction confirmed that AppleEvent termination may ask the
delegate again after asynchronous cleanup has already approved termination.
Returning terminateLater again loses the completed reply and can leave the process
waiting indefinitely. ApplicationTermination distinguishes approved, pending and
new attempts; an approved re-query returns terminateNow without repeating cleanup.
MacOSXApplication moves terminate entry to RunLoop before AppKit's nested wait,
including calls originating on the main dispatch queue. No input events are posted.

The entry point obtains an atomic, per-user bundle-identity flock lease before
constructing the delegate or modules. It holds the descriptor for its lifetime,
uses CLOEXEC and rejects symlink/non-owner/non-regular lock files. Never unlink a
held lease. Duplicate launches post one local reopen request and exit; a crash
releases the descriptor automatically. Already launched legacy clients are kept
and activated rather than killed. An update click refuses to proceed while another
same-identity process exists. Reopen during shutdown cannot revive the UI.

Lifecycle logs record build/PID, synchronous stop phases, each asynchronous module
completion and final reply duration, without filenames, file content or peer names.
Native private-process tests call NSRunningApplication.terminate from a separate
helper (the real quit AppleEvent), wait without mouse/key events, repeat quit,
refuse then retry, start eight concurrent secondary processes, and kill only their
own primary fixture to verify lock recovery. Production termination and lease code
are compiled directly into that fixture. A post-cleanup re-query must return Now.
These tests run in both native CI jobs in addition to real Sparkle cache tests.

An already running older client cannot acquire this fix from changed disk bytes.
The first upgrade still executes its old shutdown code. Only a genuinely new
0.0.174 process gains the new lifecycle behavior; installation and current-process
version remain separate verification results.
