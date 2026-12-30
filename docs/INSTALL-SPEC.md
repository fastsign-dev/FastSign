# Install screen spec

There are two install screens. An install that starts with Settings > Faster signing on (the default) gets **the signing screen**
(below, `Views/Install/Signing/`); with it off it gets **the ring** (the rest of this file, `RingScreen.swift`). It's
decided once, when the session starts (`InstallSession.usesSigningScreen`), so the switch never swaps a screen that is up.
What both use (buttons, wording, the Steps sheet) is in `InstallParts.swift`.

# The signing screen

The app is a field of points on the app page's own glass plate. It fills as the app downloads, one wave lifts it into the
solid icon at the speed it is really being signed, the icon rises clear of Apple's prompt, then settles to install.

## The picture

One Metal view (`FieldRenderer`), drawn on its own thread, so nothing SwiftUI or the signer does makes it stutter. The
shader is compiled on the phone when it's first needed, because the Linux toolchain has no Metal compiler. It draws at up
to 120 fps while the wave or the icon moves, up to 60 while the download fills, and stops when nothing moves.

- Plane, plate, thickness and light are the app page's `IconStack`: the same object on both screens.
- 72 points along a side, whatever the app. It is a picture, not a count, and no text says otherwise.
- The download fills it in reading order. Without a total size it stays a grid of pinpricks.
- The wave stands where Burrow's hashing is (`SigningEngine.hashed`, most of its work, up to 92 %), and finishes when every
  file is signed. It crosses in 0.36 s at the fastest. Apple's prompt never waits for it: the icon rises when 72 % of the
  wave is through, or at once when the prompt opens. If Burrow is still at work by then, the wave goes on following it.
- Handed to the classic signer, the wave ebbs and comes in again by step: unpacking to 30 %, signing to 70 %, checking and
  packaging to 98 %. The signer doesn't say how far through a step it is, so inside one the wave slows towards the end of
  the band and laps at the points in front of it. It never claims a percentage.
- iOS's own progress runs along the front edge of the glass, white on a faint track.
- Failed: 0.4 s to grey. A download stays as far as it got; a wave falls back.
- Reduce Motion: no wave and no travel. The points cross-fade into the icon in 0.22 s, already clear of the prompt.

## The words

One sentence, one size, three lines, always in the same place:

    YouTube                     YouTube                     YouTube is ready
    88 of 147 MB                2,914 files signed          2,914 files signed
    downloaded                  in 0.4 seconds              in 0.4 seconds
    YTKACE 1.3.1 >              Tap Install in Apple's prompt >

SF Bold with fixed-width digits, 34 on a 40 line (32 on 38 under 900 pt tall, 29 on 34 under 780). The mono face stays out
of it: digits in a second face inside a sentence break it up. Light moves instead of text: the name is bright while it
downloads, the proof once it's signed (the name steps back), the name again when it's ready. The figures count up over
0.45 s inside their final width, so nothing beside them shifts.

The fourth line (17 pt, secondary, chevron) is the build until Apple's prompt, then what iOS is doing. A tap anywhere on
the words opens the Steps sheet.

| When | Lines 2 and 3 | Line 4 |
|---|---|---|
| before the first byte | Getting ready | build |
| downloading | 88 of 147 MB / downloaded | build |
| signing for over 0.6 s, or classic | Signing / on this iPhone | build |
| classic, checking | Checking / the signature | build |
| signed | 2,914 files signed / in 0.4 seconds | build |
| Apple's prompt | the same | Tap Install in Apple's prompt |
| installing | the same | Installing to Home Screen 62% |
| waiting for iOS | Other apps are updating... | Waiting for iOS |
| old copy open | Close YouTube in the app switcher to finish updating (bright) | Installing to Home Screen |
| ready | the same proof, stepped back | none |
| ready, something left out | the note | the proof, small |
| failed | the reason and the fix | none |

### The figures

Both are measured on that install, or left out.

- **Files**: how many the app's own seal lists (`bw_sealed`), so each file in the app counts once, however many nested
  seals repeat it. The check note in the log adds those repeats up and can be higher.
- **Seconds**: from the download being ready, or the tap for an imported app, to the last file being signed. For an app
  signed ahead of the tap: what that took when it was done, hashing included. Under 0.1 s it has two decimals.

## Where things go

`SigningMetrics` works it all out from the screen. On 440 x 956:

| Name | Rule | 440 x 956 |
|---|---|---|
| Apple's prompt | centred in the window's safe area, kept clear 96 either side (84 on screens under 700 tall) | 396 to 588 |
| Buttons | 16 apart (8 under 700 tall), ending 8 above the safe area | |
| Words | 12 under that; higher when it's over and two buttons need the room | 600 |
| Picture, downloading and signing | side 284, at most 64.5 % of the width | centre 392 |
| Picture, at Apple's prompt | side at most 208, all of it above the prompt | bottom 386 |
| Picture, installing to ready | side 236 | centre 392 |
| Notes and hints | where the buttons go | |

When both Show Apple's Prompt Again and Copy Log are up and there is no room for line 4 above them, line 4 goes: the first
button says the same thing. Words that don't fit (large text, long reasons) scroll, and the picture gets out of their way down to a side of 72.

## Lenses (DEBUG)

`-FSSigning YES` picks this screen whatever Settings says. See `Debug/InstallLens.swift` for every state; `install-play`,
`install-play-ahead` and `install-play-classic` run in real time. `-FSFrames YES` prints how the last wave really ran.

# The ring

Two styles: "Ring" is the default, "Full colour" the alternative, chosen under Library > Appearance > Install screen.

Numbers are points on iPhone 17 Pro Max (440 x 956, safe area 62 to 922, toolbar row ending at 116) unless a formula
says otherwise. The code (`RingMetrics` in `Views/Install/RingScreen.swift`) computes every position from these
formulas, so other iPhones keep the same relationships.

## Grid

- 8 pt grid for every gap, size and position. 4 pt is allowed only between two lines of text that belong
  together (title and its subtitle).
- Side margin 16 (same as the rest of the app) for buttons. Text column 32 from each edge (376 wide here),
  centred.

## Fixed landmarks

| Name | Formula | 440 x 956 |
|---|---|---|
| Safe area | St, Sb | 62, 922 |
| Content top T | bottom of the toolbar row, St + 54 (measured on iOS 26 and 27) | 116 |
| Alert centre C | (St + Sb) / 2 (measured: Apple centres the alert in the safe area, not the screen) | 492 |
| Alert keep-out K | C - 96 to C + 96 (a 4-line alert title; a 2-line one measured 418 to 566) | 396 to 588 |
| Bottom button edge | Sb - 8 | 914 |
| Button | 52 high, full width minus 16 + 16, capsule | 408 x 52 |
| Button gap | 16 | |
| Stack top (2 buttons) | 914 - 52 - 16 - 52 | 794 |

## The hero

One group, centred horizontally:

| Part | Size at scale 1 | Gap after |
|---|---|---|
| Ring (stroke centre line), icon inside | ring 224, stroke 6, icon 152 | 24 |
| Title (app name, "YouTube is ready", failure title) | 34 line | 4 |
| Subtitle (build "YTKACE 1.2.2", failure reason) | 22 line per line | 24 |
| Status line (tappable, opens Steps) | 22 line | |

Group height 354. The icon to ring gap is 34 at the edge midpoints and 17 at the squircle's corners.

## Vertical rhythm per state

**Home position** (signing, downloading, installing, done, failed). The ring centre never moves between these
states, so nothing jumps when an install finishes or fails.

- Ring centre Yh = round8(middle of T and stack top - 354 / 2 + 112) = **392** (C - 100).
- Group spans 280 to 634 (measured: title 534 to 559, status line 615 to 627). It sits optically high: the 2-button stack fills the bottom on done and failed, and
  running states leave that band empty on purpose (calm, nothing to press).
- Extra subtitle lines (failure reasons) grow downwards; up to 3 lines still clear the stack by 96+.
- Done with a note ("Removed the share extension: ..." replaces the build line) allows a 4th line, which
  still clears the stack by 74+.

**Waiting for Apple's prompt** (`.waitingForApproval`). Apple's alert floats over FastSign in the keep-out band,
so the hero makes room before it lands:

- Ring scale 0.75 (ring 168, icon 114, stroke 4.5).
- Subtitle hides; the status line ("Tap Install in Apple's prompt") moves up to 8 under the title.
- Group height 168 + 24 + 34 + 8 + 22 = 256, bottom at K top - 16 = **380**, ring centre Yw = **208**
  (C - 284). Top 124, 8 under the toolbar row.
- Measured clearance to a real 2-line alert: 40 above it (status line ends at 378, alert starts at 418). The icon and the status line are never covered.
- First install only: one footnote line pair under the alert, top at K bottom + 24 = **612**, max 320 wide.
- After 8 s, "Show Apple's Prompt Again" fades into the bottom button slot (862 to 914), secondary style.

Smaller phones: if the wait group would cross T + 8, the ring scale drops until it fits (minimum 0.5).
The home group scales by the same rule against the stack top.

## Type scale (SF only; Plex Mono only for numbers)

| Role | Font | Colour |
|---|---|---|
| Title | SF Bold 28 (`.title`), 34 line, up to 2 lines, centred | primary |
| Subtitle | SF Regular 17 (`.body`), 22 line, up to 3 lines | secondary |
| Status label | SF Regular 17 (`.body`) | primary |
| Status number | Plex Mono for digits only, units and words in SF ("88 of 146 MB"), 8 after the label | secondary |
| Status chevron | SF Symbol chevron.forward, 13 semibold, 6 after | tertiary |
| First-install note | SF Regular 13 (`.footnote`), 18 line | secondary |
| Buttons | SF Semibold 17 (`.headline`) | black on lime, primary on glass |
| Steps sheet rows | SF 17 label, Plex 16 value, 52 row | primary, secondary |

No all-caps, no badges, no leaders, no stripes.

## Colour

- Canvas #0a0a0a. Behind the hero, the icon colour as a soft radial glow centred on the ring, brightness capped
  so the ring always sits on near-black (never lime on saturated colour).
- Ring track: white 10%. Ring arc: lime, one fill, round caps, from 12 o'clock clockwise.
- Failed: icon saturation 0 and 55% opacity, arc stays where it stopped and turns white 28%, glow fades out.
- Done: arc completes to a full lime ring.

## Buttons

Same height (52), same width (408), same capsule, both measured on device:

- Done: Open (lime, black text) over Done (glass).
- Failed: Try Again (lime) over Copy Log (glass, becomes "Copied").
- Waiting, after 8 s: Show Apple's Prompt Again (glass) alone in the bottom slot.
- Running: none. Hide (chevron) top left, Cancel top right until iOS starts on the app (Apple's prompt can be turned down without iOS saying so).

## Status line copy (one live line, real numbers)

| Stage | Label | Number |
|---|---|---|
| queued | Getting ready | |
| downloading | Downloading | 88 of 146 MB |
| preparing | Preparing | |
| signing | Signing on this iPhone | 40% (sign fraction) |
| verifying | Checking the signature | |
| waiting | Tap Install in Apple's prompt | |
| installing | Installing to Home Screen | 62% when iOS reports it |
| done | Installed in | 19 s |
| failed | Stopped after | 12 s |

## Steps sheet (one tap on the status line)

Medium and large detents, title "Steps", Copy Log in the toolbar. Rows: Download, Prepare, Sign on this
iPhone, Verify, Apple's prompt, Install, each with a mark (lime tick done, spinner active, empty waiting,
cross where it failed), SF label, one value per row right-aligned: the live figure while a step runs, its
duration once done. Footer row: Total.

## Transitions (morph, never cut)

- Ring arc: animates every progress change (smooth, 0.5 s).
- Status label: blur replace between steps (the old and new labels never overlap or truncate); numbers roll
  (`numericText`). The chevron hangs off the trailing edge so the words stay centred (measured 220 of 440).
- Home to wait: the whole hero moves and scales in one spring (smooth 0.55 s), the subtitle fades out in the
  first 0.2 s, the first-install note fades in after 0.3 s. Wait to installing reverses it.
- Done: arc fills to 1, the title cross-fades to "YouTube is ready", the icon settles with one small bounce,
  buttons rise 16 and fade in.
- Failed: the icon and arc drain to grey over 0.4 s, title and subtitle cross-fade, buttons rise in.

## Full colour

Same grid, landmarks, hero, type, buttons and transitions as Ring; measured identical to the pixel on device.
Only the colour changes:

- The whole screen is the icon's dominant colour, brightness capped at 0.6 at the top, falling to 38% of it at
  the bottom so white type and the glass buttons keep contrast. Type is white in either appearance.
- Lime never sits on the app colour: the arc is white on a white 20% track, Open is white with black text.
- Failed: the field drains to graphite (white 16% to 6%) over 0.5 s, the icon greys as in Ring, and Try Again
  goes back to lime because it now sits on grey.
- The Steps sheet and the toolbar keep the app's normal materials.

## Lens (DEBUG only)

`-FSLens install-download | install-sign | install-wait | install-installing | install-done | install-fail |
install-steps`, plus `-FSInstallStyle ring | fullColour`, frozen states of a real catalogue build (YouTube, YTKACE) with real-looking timings. Release
builds compile the lens out.
