# Tripwire

Tripwire 0.1.0 watches web pages in a native macOS console. It checks until you quit; closing the window leaves it running. The Dock badge and All pages count include every open change, including changes on paused pages. Add a page with an HTTP or HTTPS address, choose whether to watch anything changing or a phrase appearing or disappearing, and optionally set a custom interval. The default is one hour. A difference must persist across checks before Tripwire opens a change; mark it seen to accept the latest capture. Failure alerts default to three consecutive failed checks and can be acknowledged.

## Requirements and development

macOS 27 or newer and Xcode or Command Line Tools with Swift 6 and the macOS 27 SDK are required. From the repository root:

```sh
make -C tripwire build
make -C tripwire test
make -C tripwire release
make -C tripwire snapshots
```

The release bundle is `tripwire/build/release/Tripwire.app`. Release signing requires a stable existing code-signing identity; the default is `CodexBar Local`. Set `SIGN_IDENTITY` to an exact identity name or full fingerprint to select another. Ad-hoc signing is unsupported. `make -C tripwire signing-preflight` resolves the identity. Tests use synthetic pages, isolated data and service doubles. Snapshots are written to a private temporary directory and the command prints its cleanup path.

## Sign-in and notifications

Open a watched page in Tripwire's browser to sign in. The browser and checks share WebKit's default website data store; Tripwire does not import another browser's cookies or store credentials itself. Settings can clear this sign-in data and request fresh checks. Tripwire requests notification permission at launch. Change notifications can open the page or mark it seen; failure notifications can be acknowledged. Settings offers a test notification and retry for failed posts. Open at login is controlled by macOS in Settings and starts off unless registered.

macOS removes notifications asynchronously. If removal races a new post for the same page, one banner can be lost; the console still shows the current state.

## What checks can see

Tripwire captures content in the main document when the page settles. It can miss iframes, virtual lists that discard rows, content requiring a click, and content arriving after settling. Captures retain up to 20,000 normalized nonempty lines of at most 500 characters and up to 20,000 valid HTTP(S) image URLs of at most 8,192 bytes each. Image addresses have their query and fragment removed before comparison; replacing image bytes at an unchanged address is invisible. A refusal after a readable baseline is a failure. An initial refusal becomes the baseline, and further refusals retain it rather than counting as failures. If a site keeps refusing Tripwire, sign in using its browser or watch another page on that site.

Automatic noise learning ignores values that vary between paired loads. It can mask a real change that arrives between loads or when one load misses content. Review and reverse learned values under Ignored lines. A manual ignore matches exact content, so slowly changing text must be ignored again for each new value. The evaluator's noise guard limits learning when too little stable content remains.

## Private state

The database and lock live in `~/Library/Application Support/Tripwire/`; the directory is mode 0700 and regular database files are mode 0600. WebKit manages cookies and website data under the user's Library. Runtime state belongs outside this public checkout.

## Installation

The signed app installs at `/Applications/Tripwire.app` through `node tools/deploy_tripwire.mjs` or `make -C tripwire install`. See the [deployment guide](../docs/local_deployment_sync.md#tripwire-app-deployment) for dry-run, audit and rollback. The [Validation Matrix](../agents.md#validation-matrix) lists the installer lifecycle suite.
