# Quiet preparation, explicit installation

macos-x reuses Sparkle 2.10.0's signed feeds, native architecture routing,
archive verification and installer. Automatic checks retain the user's existing
preference and hourly scheduling. Sparkle's automatic-install option stays off:
`SUAllowsAutomaticUpdates` / `SUAutomaticallyUpdate` are deliberately false.
The custom scheduled user-driver choice starts the framework's regular download
and preparation path; it does not authorize its separate installation reply.

Before handing off explicit installation, persist one advisory target-build receipt.
Only a later process actually running that build or a newer build clears it.
An old-version relaunch offers a check/retry action, never an unverified ready
restart; the receipt never carries installation consent across processes.

The header stays empty while checking, downloading or extracting. Only
`showReady(toInstallAndRelaunch:)` (or a genuine resumed installing stage) exposes
a versioned circular restart arrow. The context menu and application menu use the
same explicit restart wording. During menu tracking, wording and click intent
are frozen; a changed state is disabled until reopening. A queued old check
cannot silently authorize restarting into an unseen prepared version. Clicking a ready action consumes its reply once;
there is no second download/installation confirmation. Manual checks may show
progress and errors, but likewise stop at ready. Background preparation, errors
and completed-install acknowledgements do not present windows or steal focus.

Preparation may create Sparkle's temporary installer helper; there is no new
permanent helper, network observer, animation timer or polling loop. Non-writable
app/parent directories defer preparation to an explicit manual check so the
background path does not knowingly request administrator interaction. A system
permission change during preparation remains controlled by the framework.

## Ordinary quit versus update restart

A prepared Sparkle installer would normally install on host exit, even if its
ready reply is retained. Ordinary quit therefore cancels the unapproved prepared
installation with `.skip`, then waits for `didFinishUpdateCycle` before stopping
modules and allowing AppKit to exit. Download cancellation is consumed once and
invalidated when extraction begins. Quit during extraction waits for ready,
cancels there, then drains the cycle. A 30-second bound refuses the quit rather
than allowing an unapproved installation or waiting forever; modules stay intact.
The new normal-ready cancellation does not skip this version in future checks.
A resumed installing-stage choice inherited from older clients uses Sparkle's
older skip semantics; a manual check can still retrieve that version again.

Explicit update restart checks active recording/saving, screenshot acquisition,
editing and pins, file operations and incoming/outgoing transfers. Existing pins
are unsaved in-memory content, even when hidden; users must save/close them first.
An idle paired connection is safe to close. AppKit checks again when termination
arrives to cover a task starting between the click and the installer quit signal;
a refused quit can retry the existing installer without downloading again.

Quit cleanup is single-flight, replies once, and starts after the delegate has
returned `terminateLater`, including fully synchronous cleanup. Explicit quit
commands enter through a RunLoop callback instead of a main-dispatch block:
AppKit's nested termination wait must not block the same dispatch queue needed
by cleanup callbacks. Background updater cleanup uses the engine cycle-completion
callback, not an assumed cancellation delay. Installation completion in the old
process acknowledges without accessing the replaced bundle or claiming that the
new process has been observed.

## Verification boundary

- Injected engine/UI regression: readiness only after preparation; one-shot
  consent; busy/retry; stale actions; cancellation at each phase; bounded quit;
  duplicate/synchronous termination callbacks; manual permission fallback.
- Offscreen native UI: hidden during preparation; circular ready action with
  target version; cancellation removes it; both languages and menu wording.
- Real Sparkle lifecycle: ephemeral private host identities and signing key,
  signed loopback-only feed and archive, real extraction/preparation, cancellation
  and ordinary host exit. After exit, the old private app remains at version 1.
  A tampered archive must fail cryptographic validation before readiness. This
  never approves installation, opens a window, uses product keys or touches
  `/Applications`, real preferences or the public update feed.
- Both native CI runners repeat these checks and the full existing suite. Release
  verification separately checks signed public feeds, bytes, package identity
  and native architectures. Actual product installation/relaunch and preservation
  of the user's live desktop/permissions remain user acceptance checks.

The first upgrade into this version runs through the previous client's updater.
Quiet preparation and the new restart action apply after that upgrade, when a
subsequent update is available; they cannot retrofit code already running.
