# Capture, Pinning, and Local Development

**English** | [简体中文](SCREENSHOT-DEVELOPMENT.zh-CN.md)

## Language and Shortcuts

The Language option at the top of Settings → General supports System Default,
Simplified Chinese, English, Traditional Chinese, and the other translations included in the app.
The selection is saved only in this version's own `AppleLanguages` preference.
It does not change the macOS language or the original Maccy's settings.
Language names appear in their native scripts so you can switch back from an unfamiliar language.
After making a selection, click Restart to Apply to update menus, settings, and capture messages.
This internal restart preserves clipboard history but closes temporary pinned images held only in memory.

Settings → Shortcuts lets you customize shortcuts for opening the history, pinning and
deleting history items, toggling the preview, capturing the main display,
capturing a region, capturing and pinning, and pinning a clipboard image.
Each row has a shortcut recorder; run capture actions from the Capture menu instead.
Click anywhere on an in-window group header to expand it and change keys for selection, annotation,
and pinned images. When recording a shortcut or restoring its default, only that combination is
checked against assignments in overlapping contexts, app menu shortcuts, and known macOS shortcuts.
This does not detect every third-party shortcut.
Region capture defaults to F1 and capture-and-pin to F3, both without modifiers.
Main-display capture and pinning a clipboard image have no default shortcut; assign one if needed.
Existing saved shortcuts are preserved. Depending on macOS keyboard settings, hold Fn to send
F1 or F3 instead of triggering a system action.
Quit the original Maccy before running this version to avoid competing shortcuts.
At startup, this version checks whether another copy is running and exits with a message
if it detects one, without clearing history.

The Capture menu at the bottom of the history list provides the same four actions,
with crop, display, pin, and image icons.
The history panel, settings window, selection notices, preview controls, annotation, and OCR panels
use Liquid Glass on macOS 26 or newer, with frosted material on earlier releases. Settings use
glass surfaces over a softly coloured window backdrop so the desktop does not show through the text.
Settings use solid surfaces if Reduce Transparency is enabled. The sidebar stays visible while the
detail pane scrolls. Ignore shows full category names and a compact message for empty rule lists.
Clipboard and capture shortcuts use the same
single-column layout with right-aligned recorders. Glass does not alter the pinned image itself or exported pixels.

## Capture Previews and Region Selection

Main-display capture opens inline annotation directly; ordinary region capture first lets you adjust the box.
The captured image stays at its original screen position, with a compact floating tool strip beside it,
instead of opening a separate titled editor. Nothing is copied or added to history until you confirm
Copy or Pin. Cancel discards the new capture.

After confirming Copy, a compact preview of the
actual image appears in the lower-left corner of the target display, up to 220 × 150 points.
It includes small close, annotation, and pin buttons instead of a large text notification.
The preview does not take keyboard focus and disappears after 2 seconds, even while hovered.
Click its pin button to keep the image on screen.
Capture and Pin creates a pinned image directly, without an additional preview.
Starting another capture first closes the old preview so it is not included in the next screenshot.
Previews are held only in memory.

Region capture uses the app's own crosshair and selection overlay.
After releasing the mouse, drag inside the box to move it or drag a corner to resize.
Arrow keys move the pointer before selection, or the box after selection, by one screen point;
hold Shift to move by ten. Hover over a window to automatically preview its bounds;
with Accessibility permission, Option-Tab moves to a parent and Option-Shift-Tab returns to a finer hovered element.
Click the highlighted element to select it, or drag to select a free-form region. Apps without accessible elements fall back to their window.
Releasing the selection shows drawing, undo/redo, OCR, Cancel, Copy, Pin, and Save PNG on one toolbar.
Click a drawing tool to start in the same selection, or press E to select the arrow.
Move or resize the selection before choosing a tool.

Before drawing, choose **Long Screenshot** to capture scrolling content in a region (not available in capture-and-pin).
The selection becomes a live, click-through hole: scroll the underlying app with the wheel or trackpad.
A separate glass panel shows the stitched thumbnail and pixel size. Enter / ⌘C copies, P pins,
and Esc / ⌘W cancels. Start anywhere and scroll in either direction; revisiting captured rows does not duplicate them.
Alternatively, choose **Auto-scroll up** or **Auto-scroll down** (requires Accessibility permission).
If access is missing, copy any partial image you want to keep. **Open System Settings** ends the capture so that Settings itself will not be captured. Allow Maccy Capture in Accessibility, return to the page and start a new capture. Manual scrolling does not require this grant.
Keep the selection center over the scrollable content. Auto-scroll targets the window that receives mouse input there, skipping click-through overlays. macOS may move the pointer to that point. Each step waits for a verified match, and scrolling stops if another window takes over the target.
If the first frame is unavailable, capture retries once and reports an error if the retry fails.
Missing frames or unverified overlaps pause auto-scroll, editing, copying and pinning without discarding stitched rows. If matching fails for a second, scroll back into the captured area to re-anchor.
Editing, copying and pinning wait up to two seconds for a verified final frame. If the page is still moving or capture stalls, stop scrolling and try the action again. A late frame never completes an expired request.
Click, scroll manually, drag, or move the pointer more than six points from its starting position to stop without discarding the image. Auto-scroll also stops at a page edge or if matching fails to recover.
Captures exclude all capture controls; unchanged, blank, or unmatched frames do not extend the image. Sticky headers and footers
are kept once. The normal selection timeout stops, but display-layout changes still cancel;
capture pauses at the 100-million-pixel limit so you can copy or pin the result.

Press Enter or ⌘C to copy, P to pin, or ⌘S to save; press Esc or ⌘W to cancel.
Right-click cancels; while entering text, Esc first discards that text.
The toolbar is placed below the image when space allows, above it near the screen edge,
or inside the available display area for full-screen captures. It is never part of the exported PNG.
Drag its grip or empty background to move it away from content you want to annotate.
The Capture and Pin shortcut captures and pins immediately when you release the mouse.

Editing, OCR, or saving captures the selected region in memory with ScreenCaptureKit, excluding the selection windows.
When copying or pinning directly without editing, the app first closes all selection windows, waits 120 milliseconds,
then silently captures the selected rectangle with `/usr/sbin/screencapture -R... -x`.
Neither path launches the system's interactive screenshot interface.
Each display uses its Core Graphics coordinates, including secondary displays above or to the left
of the main display. Only one capture can run at a time.
An unfinished selection expires after 120 seconds; once the editing image is ready, that timer stops.
Quitting terminates the task.
Only the temporary selection windows use the Core Graphics overlay level to appear above system search and
other floating panels without activating the app. They can participate in other apps' full-screen Spaces
and Stage Manager sets. Keyboard focus goes to the display under the pointer, falling back to the first display.
When the shortcut fires, every display is captured once (in parallel, by screen rectangle on macOS 15.2+ so window shadows match the live screen) and the windows show that frozen picture under a 12% shadow outside the selection;
copying, pinning and editing cut the selection from it, so content that disappears while selecting is still captured;
hover detection uses the window list taken at the same moment.
If the frozen capture fails, the windows stay transparent and the selection is captured live. They do not use the screen-saver level.
All selection windows close on completion, cancellation, timeout, a change in the displays' arrangement, size or scale, or app exit;
Dock, menu bar and Space changes (for example another app launching or activating) keep the selection open.

Captures are temporarily stored locally in a directory with `0700` permissions.
Temporary files are cleaned up on completion, cancellation, and failure.
Successful capture output is copied to this Mac. Pausing collection, ignoring the next copy or source app,
or disabling image storage skips history and automatic OCR without suppressing the preview or pin.
Copying OCR results also uses this Mac’s clipboard only, not Universal Clipboard.
Screenshots and screen pins added to history are indexed by Apple Vision in the background.
Search for text in the image to find the original screenshot; the image and its title are unchanged.
If the history write fails after the clipboard succeeds, the preview or pinned image still appears,
and the app warns about the history write error. Pinned windows keep their images only in memory.
Images and recognized text are not sent to network services.

## Pinned Images and Zoom

Drag to move a full-size pin. Scroll to adjust opacity, or hold Option while scrolling
to zoom. Two-finger trackpad pinch also zooms. Momentum scrolling is ignored.
Only the image under the pointer receives these events; no global event monitor or extra permission is used.

Zoom preserves the aspect ratio and tries to keep the pointer position fixed.
Near a display edge, the image is repositioned to keep it fully visible.
Its maximum size is limited by both five times the original logical image size
and the current display's visible area.
Zoom changes only the display size; it does not resample the source image or rewrite the clipboard.
Multiple pins on the same display automatically form one thumbnail stack at the bottom-right.
Drag the card within its display; paging and adding pins keep it there. Expand a pin to move it between displays.
Scroll over the card (or use arrow keys when focused) to browse currently pinned images.
Click the expand button to keep that pin separate until it closes, even when more pins are added.
A lone remaining pin restores its previous size. Click-through pins stay outside the stack.
Turn off **Automatically stack pinned screenshots** in General settings to restore existing stacks
and leave new pins at full size. Turning it back on resumes stacking the next time you pin.

Option-drag a pin or thumbnail onto an app that accepts files to attach a full-resolution PNG without
changing the clipboard. Double-click to close the current pin. To edit, right-click and choose
Annotate…; use Crop to drag out the area to keep, then Apply to update the pin.
Esc in Crop mode resets the crop.
Right-click Copy, the close button, and Esc / ⌘W to close or ⌘C to copy still work on a focused pin.
The initial pinned size also fits within the current display's visible area.

This local version currently does not enable App Sandbox because its capture backend launches
the system `screencapture` tool.
This does not mean global shortcuts require the sandbox to be disabled;
there was no evidence for the earlier assumption that sandboxing caused shortcut failures.
An App Store version would need a separate sandbox-compatible capture backend.

## Build Locally

```sh
bash script/setup_local_signing.sh
./script/build_and_run.sh --build-only
```

The signing setup creates a reusable self-signed identity named `Maccy Capture Local Signing`
in the login keychain. It is trusted only for code signing by the current user,
not for website trust or public distribution. Its private key is not uploaded.
Subsequent builds reuse this identity rather than defaulting to a new ad-hoc signature.
The upstream author's private key is not needed.
To use your own existing developer identity, set `MACCY_SIGNING_IDENTITY`.
Use `MACCY_SIGNING_IDENTITY=-` only for temporary tests, not everyday installed builds.

A local self-signed identity has no Apple Team ID and cannot satisfy Hardened Runtime's
same-team library validation.
The script therefore disables Hardened Runtime only for local self-signed and ad-hoc debug builds.
The project's distribution settings are unchanged; builds signed with an Apple developer identity
retain Hardened Runtime.
Local self-signing is not Developer ID signing or notarization.

Build output:
`/private/tmp/MaccyDerivedData/Build/Products/Debug/Maccy.app`.
Override the build directory with `MACCY_DERIVED_DATA`.
Running the build script without `--build-only` builds the app, backs up the old modified version,
installs it at `/Applications/Maccy Capture.app`, and launches it from that fixed path.
Set `MACCY_INSTALL_BUNDLE` to override the install path for local debugging.
Use `--build-only` to leave the installed app untouched, and use **Check Now** in the app's
software update settings for routine updates.
It does not modify `/Applications/Maccy.app`.
If another Maccy is running from a different path, the script asks you to quit it
instead of running two versions together.

## GitHub Actions Packaging

The workflow is `.github/workflows/build-capture.yml`.
It runs on pushes to `master` / `main`, pull requests, and manual dispatch.
The build job has read-only source permissions.
After a successful default-branch build, a separate publishing job creates a
`maccy-capture-vMAJOR.MINOR.PATCH-buildBUILD` prerelease with its changes.
Build jobs cannot write repository contents.
Pull requests never publish. In-app updates require the release to be publicly accessible.

Branch pushes and pull requests that change only Markdown, `docs/`, `LICENSE`,
issue or pull request templates, `.gitignore`, or `.gitattributes` do not trigger builds.
Changes that also affect code still trigger a build.
Stable tag pushes and manual dispatch are not subject to this documentation filter.

The pipeline uses Xcode 26.6 on GitHub's hosted `macos-26` runner.
It runs the complete `MaccyTests` target, not `MaccyUITests`. Tests use generated images,
simulated input, an isolated clipboard and history, and a local WebKit fixture.
With Apple Swift 6.3.3, the Release optimizer's `EarlyPerfInliner` pass crashes
in the synthesized `FloatingPanel` deinitializer on both `arm64` and `x86_64`.
An explicit empty `FloatingPanel` deinitializer marked `@_optimize(none)` works around
the crash without adding any cleanup or changing the window lifecycle. Release builds
retain the project's whole-module `-O` optimization for the rest of the app on both architectures.
The packaging script passes `-xcconfig script/Release.xcconfig`. Include that option when running
`xcodebuild` directly from the repository root; Xcode does not load this file automatically.
It builds only the `Defaults` target as a static library in Release, avoiding the Intel linker's
ambiguous Objective-C protocol references during the intermediate relocatable link.

After tests pass, `script/package_release.sh` builds a universal Release application
and verifies its signature, modified bundle identifier, and `arm64` / `x86_64` architectures.
It produces:

- `Maccy-Capture-VERSION-buildBUILD-REVISION-universal.zip`: `Maccy Capture.app` and license files.
- A matching `.dmg`: the app, an Applications shortcut, and license files.
- `SHA256SUMS.txt`: SHA-256 checksums for both packages and the build information, plus the update metadata after signing and the appcast at publication.
- `BUILD-INFO.txt`: version, source revision, architectures, and signing limitations.
- `UPDATE-METADATA.json`: archive length, SHA-256, build version, and public Ed25519 signature
  for default-branch updates; never a signing secret.

The ZIP, DMG, and app itself retain the original upstream `LICENSE`,
`DISTRIBUTION-NOTICE.md` in English, `DISTRIBUTION-NOTICE.zh-CN.md` in Simplified Chinese,
and the third-party license directory.
Packaging checks each locked dependency and fails if its checkout or full license text is missing,
rather than silently omitting it.
Source records include dependency repositories and locked revisions.
After copying these resources, the staged app is re-signed and verified.
The packages do not include private keys, and packaging does not modify the installed app.

Successful artifacts are retained for 14 days and failure diagnostics for 7 days.
Successful default-branch builds each publish a separate test build in Releases
with the ZIP, DMG, `SHA256SUMS.txt`, and `BUILD-INFO.txt`.
Before creating a draft or uploading files, both release jobs check the signature format and archive digest
in the update metadata and verify that the checksum list covers the ZIP, DMG, build information, and metadata.
They run `sha256sum --check SHA256SUMS.txt` (or `shasum -a 256 --check`), keep the original four digests,
add the appcast digest, recheck all five files and compare all six draft asset digests before publishing.
The release stays a draft until the signed ZIP, supporting files, and `capture-appcast.xml` upload.
If an upload is interrupted, rerun the job with the same artifacts. Publishing resumes the matching draft,
skips assets with matching digests, and retries incomplete uploads. A published release is never overwritten.
To publish a stable release, commit the matching app version and `docs/releases/VERSION.md`,
wait for a successful default-branch push build, then push `maccy-capture-vMAJOR.MINOR.PATCH`
at that commit. **Publish stable release** verifies the commit and reuses its signed ZIP and DMG
without rebuilding. It generates the appcast using the **stable Release's ZIP asset ID**,
uploads the checksums, then publishes as Latest (not a prerelease).
The workflow can also be dispatched manually from the default branch.

Open Actions → Build Maccy Capture in this repository to view runs and download artifacts;
select Run workflow to build manually.
Manual builds on the default branch also update the test release;
other branches and pull requests provide artifacts only.
Private-repository macOS builds may count against GitHub Actions usage;
consult your account's current limits and billing settings.

Default-branch packages reuse the configured CI-only self-signed certificate, with a designated requirement
that matches the bundle identifier and certificate fingerprint. Other CI artifacts and local
packages are ad-hoc signed. Neither signature is Developer ID signing or notarization.
The first update from an older signing identity can require granting permissions again.

To enable fixed signing for published builds, authenticate GitHub CLI as a repository administrator
and run `bash script/setup_release_signing.sh OWNER/REPO`. It configures the
`MACCY_RELEASE_SIGNING_IDENTITY` repository Actions Secret without using the local development certificate.
Keep the backup file printed by the script offline and private: it contains the release signing key.
Reuse this identity for both preview and stable packages; replacing it changes the identity
that macOS uses to recognize the app. If the secret is missing or unusable, CI warns and publishes an ad-hoc build.
Only release packaging gets this secret; it is not passed to Xcode,
tests, pull requests, or package artifacts.

`SPARKLE_PRIVATE_KEY` is separate and used only to authenticate update archives after packaging.
Public distribution requires your own Developer ID signing, notarization, and credential management;
do not use the upstream author's certificate or upload local private keys to impersonate an official build.

To create downloadable packages locally without installing or restarting the app:

```sh
bash script/package_release.sh
```

Output defaults to `dist/` within the source directory, with intermediates in `build/ReleaseDerivedData/`.
Override these with `MACCY_DIST_DIR` and `MACCY_DERIVED_DATA`.
Dependencies are locked in `Maccy.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
Third-party GitHub Actions are pinned to verified full commit hashes.
`.codex/`, build output, environment files, and common certificate or private-key formats
are excluded by `.gitignore`.
Do not commit real screenshots, clipboard databases, personal information, or signing materials.

## Application Identity and Permissions

This version appears as `Maccy Capture` and uses the separate bundle identifier `local.maccy.capture`.
It avoids sharing the original identifier, which could cause macOS to relaunch the wrong application.
On first launch, the app locally migrates upstream preferences without overwriting existing
preferences in this version or deleting the originals.
History continues to use the existing local Maccy database.
The official automatic updater remains disabled; the separate repository updater cannot install
official releases over customized features.

## Repository Updates

`SoftwareUpdater` is a single application-lifetime Sparkle controller started after normal launch.
When enabled, automatic checks run at launch, when enabled in settings, and about once a day thereafter.
Manual checks remain available.
Each check anonymously resolves the configured channel. Stable (default) accepts only a published
`maccy-capture-vMAJOR.MINOR.PATCH` release from GitHub's Latest Release endpoint; Preview selects
the newest complete stable release or per-build prerelease by update time in the repository's public Atom feed.
Channel changes do not downgrade the app.
Each check reads `UPDATE-METADATA.json` and confirms `capture-appcast.xml` exists for the selected tag.
Sparkle loads the feed from the tag's public download URL. The updater checks the archive length and rewrites
the repository's asset-ID URL to the versioned ZIP URL derived from the tag and metadata.
Background discovery is deferred during capture or annotation and retried later; repeated checks cannot overlap.
Sparkle's independent scheduler and automatic installation-on-quit are disabled.
The user confirms installation, which then restarts the running host bundle at its existing path.
That restart bypasses Clear History on Quit, just like the existing internal restart.
Temporary pins and unsaved annotations do not survive restart.

Discovery inspects the Latest redirect without following it. Metadata and feed checks permit redirects only
to GitHub's release asset CDN. External release notes and system profiling are disabled.
An unavailable or invalid release, mismatched package, or signature failure leaves the existing app intact.

The update archive is signed after all packaging modifications with a dedicated Ed25519 key.
`SUPublicEDKey` is committed in the app's Info.plist, and `SUVerifyUpdateBeforeExtraction` is enabled.
The signing script independently verifies the signature with that pinned public key before publishing.
The local update key uses Sparkle Keychain account `local.maccy.capture.updates`;
only this dedicated key is also stored as the repository's `SPARKLE_PRIVATE_KEY` Actions Secret.
Do not rotate it casually: already-installed clients trust the original public key.
The existing `Maccy Capture Local Signing` certificate and private key stay on the local Mac.
Update authentication is separate from application code signing and notarization.

CI assigns `CFBundleVersion` as `1100 + GITHUB_RUN_NUMBER`, followed by the run attempt (the offset is 1100 so builds of the re-created repository stay above earlier builds, up to 1058).
For example `1142.1` and `1142.2` are different upgradable builds even when the marketing version remains `2.8.0`.
Local developer builds default to build `1000`; `MACCY_BUILD_VERSION` can override packaged build numbers.
Keep the workflow's build counter monotonic; do not reset it or reuse the same version for different archives.
Maccy Capture only uses its release-hosted `capture-appcast.xml` and ships no local appcast.
Clients without the new updater need one manual installation before subsequent in-app upgrades.

After the bundle identifier changes, grant screen recording and any required accessibility permissions
to `Maccy Capture` again.
The app actively requests screen recording permission at most once per process.
The first request is not immediately followed by the app's own permission explanation.
The settings prompt appears only on a later capture attempt if permission is still unavailable.
Restart This Version waits for the current process to exit and then launches the current app's full path,
not an app found by name or by the upstream identifier.
An internal restart does not run Clear History on Quit.
A persistent local signature cannot guarantee that macOS will never request permission again;
system policy, signature changes, and installation paths still require real-device validation.

## Regression Tests

```sh
xcodebuild -project Maccy.xcodeproj -scheme Maccy -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath /private/tmp/MaccyCaptureAgentTests \
  -only-testing:MaccyTests -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGNING_ALLOWED=YES \
  ENABLE_HARDENED_RUNTIME=NO test
```

Tests use generated PNGs and simulated processes to cover cancellation, launch failures, invalid files,
temporary directory permissions and cleanup, timeouts, unresponsive processes, repeated triggers,
task cancellation, negative-coordinate displays, and pinned-window cleanup.
They do not start a real capture or read or modify the user's clipboard.

Zoom tests use generated images, simulated wheel and pinch events, and virtual display rectangles.
They cover actual image-view event forwarding, Natural Scrolling, zoom anchors, aspect ratios,
size limits, negative coordinates, extreme aspect ratios, and rejection of momentum or invalid input.
They do not show test windows, send global input events, or read the desktop.
Real trackpad behavior still needs manual verification.

Preview tests cover the default 2-second timeout, actual image binding, pin callbacks,
non-activating windows, and multiple-display bounds.
The scrolling test opens a local WebKit window, delivers scroll events to that view only,
and compares the exported PNG against an independent rendering of the same page.
Selection tests use virtual displays and injected callbacks.
They cover moving and resizing, coordinate conversion, inline annotation and immediate pinning on mouse release,
keyboard actions, empty selections, repeated triggers, cancellation, timeouts,
and cleanup after display changes, without reading the desktop.
Identity and permission tests use simulated authorization callbacks and an isolated preference domain.
They cover request deduplication, reentrancy, externally granted permissions, preference migration,
the separate identifier, disabled official updates, and full-path restart arguments.

Tests use ad-hoc signing in a separate Derived Data directory.
They do not overwrite the daily build's signature or replace or restart the installed app.
These tests do not replace real-machine checks for screen recording permissions,
shortcut conflicts, and selection interactions.

## Image Annotation

All annotation entry points use a borderless in-place overlay, not a separate editor window:

- Choose a drawing tool right beside the selected region, or capture the main display.
  Region editing keeps the original selection window and the toolbar in place.
  The original remains in memory without first entering the clipboard or history.
- Click the pencil button in the 2-second preview after copying. The inline overlay opens and the preview closes
  immediately; its original automatic timeout is not extended.
- Choose Annotate… from a pinned image's context menu or press ⌘E while it has keyboard focus.
  Edit over that image's current screen rectangle and apply changes back to the same pin.
  Only one annotation session is allowed at a time; repeated capture shortcuts bring it forward.

Tools include arrows, rectangles, ellipses, a freehand brush, single-line text,
and opaque solid-color covers.
The toolbar and OCR results use native Liquid Glass on macOS 26 or later and frosted material on earlier versions.
Both follow the system appearance. Dividers separate drawing, undo/redo, and output
actions, and the active tool uses the system accent color. The toolbar still wraps on narrower displays.
Click a swatch or open the adjacent color picker to set the color for new marks, including covers. Drag the size slider
to adjust stroke width (1–40 pt) or, with the text tool selected, font size (10–120 pt).
Click to enter text, press Enter to confirm, then drag the text with the text tool to move it.
Esc cancels the current input or drag, and a completed move can be undone or redone.
Undo and redo support ⌘Z / ⇧⌘Z.
Line width and text size are chosen relative to the displayed canvas,
while annotations are stored in original-image pixel coordinates.
The image keeps its capture rectangle and native aspect ratio; there is no independently resizable editor.
Export retains the original pixel resolution regardless of the screen's backing scale.
The compact toolbar groups drawing tools on the left and output actions on the right, with a second
row for the palette and the contextual size slider.
Narrow displays wrap the controls; display-configuration changes close the overlay without exporting.

Copy and Finish copies only the flattened PNG to the local clipboard and saves it if history rules permit;
when editing a pinned image, it also updates that image.
For a new capture, Pin to Screen exports the flattened image, applies the same history rules,
and creates a pinned image.
For an existing pinned image, Apply to Current Pin updates only that image in memory
without overwriting the clipboard.
Save PNG opens a local save panel; ⌘S is also supported.
Canceling the save does not close the editor.
Canceling or closing the editor leaves the original unchanged.
Closing its source pin also closes the editor so edits cannot be applied to an invalid target.
Reopening a completed pinned image uses the flattened result as the new base;
editable undo layers do not persist across sessions.

Rendering uses the original `CGImage` pixel dimensions.
Export creates a new flattened PNG without embedding the original or removable cover layers.
Covers use the selected color at full opacity, align to whole pixels, and are drawn after all other annotations.
Changing color opacity or adding text later cannot reveal the image beneath a cover.
The text-recognition button runs Vision on the **flattened** image, including covers and any active pin crop, with support for
English and available Chinese models. Narrow crops get a background-colored margin and are enlarged for OCR only.
This does not change the screenshot or recover strokes outside the selected area; include whole characters when framing text.
If the first pass finds no text, the app retries with enlarged pixels when possible and without language correction.
Results stay next to the toolbar in a scrollable card.
Select and copy a passage or click **Copy All Text**; nothing is copied automatically.
This is not automatic redaction. No image or recognized text is sent to a
server, network API, or training service.

The original behind a capture preview or pinned image may already be in the clipboard and history.
Adding a cover later does not retroactively delete that original.
To cover sensitive content before it enters history, use Capture → Annotate In Place → Copy / Pin / Save,
or save only to a local file.
Canceling an annotate-first session discards it; its temporary capture files are still cleaned up
by the original capture session.

Annotation tests use only generated color-block images and virtual windows.
They cover PNG resolution and orientation, all tools, opaque cover pixels, undo and redo,
invalid input, canvas coordinates and text entry, injected export callbacks,
preserving edits after cancellation or failure, preview and pin entry points,
the selection annotation branch, and window cleanup. Inline-overlay tests also cover screen-coordinate
placement, borderless non-activating panels, full-screen and negative-coordinate displays, narrow-display
toolbars, direct copy/pin buttons, keyboard completion, and display-change cancellation.
Tests do not read the real clipboard, history, or desktop.
The editor layout preview is rendered only from a hidden test window
to `/private/tmp/maccy-annotation-editor-synthetic.png`.
