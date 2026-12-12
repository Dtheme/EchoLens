<div align="center">

<img src="Assets/EchoAppIcon.png" width="84" height="84" alt="EchoLens" />

# EchoLens

<p>
  Real-time dual-stream subtitles, screen-region OCR, and document translation for macOS.<br />
  Captures microphone input alongside isolated per-app system audio in a click-through overlay.
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/tag/v0.1.0"><img src="https://img.shields.io/badge/release-v0.1.0-18181B?style=flat-square&labelColor=27272A" alt="Release v0.1.0" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/macOS-26%2B-18181B?style=flat-square&labelColor=27272A" alt="macOS 26+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18181B?style=flat-square&labelColor=27272A" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.1.0/EchoLens-0.1.0-1.dmg"><b>Download for macOS</b></a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#installation">Installation</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#capabilities">Capabilities</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#shortcuts-and-gestures">Shortcuts</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#development">Development</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="README.zh-CN.md">简体中文</a>
</p>

</div>

## Screenshots

<p align="center">
  <picture>
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/live-captions-compact.webp" />
    <img src="docs/assets/screenshots/live-captions.webp" width="840" alt="Live bilingual captions from the microphone and system audio" />
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-narrow-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/gallery-narrow-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-wide-dark.webp" />
    <img src="docs/assets/screenshots/gallery-wide-light.webp" width="840" alt="EchoLens shows a bilingual session, a translated excerpt from Franklin’s Autobiography, the menu bar, screen-region OCR, and Quick Translate." />
  </picture>
</p>

## Installation

EchoLens requires **macOS 26** or later. The Release build includes both Apple silicon (`arm64`) and Intel (`x86_64`) in the app and its bundled ONNX Runtime. Apple silicon has been tested. On a Tahoe-compatible Intel Mac, local transcription depends on the speech models Apple makes available for the device and language. End-to-end testing on a physical Intel Mac is pending. [Compatible Macs](https://support.apple.com/en-us/122867) · [Apple SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber)

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <h3>Install the signed app</h3>
      <p>
        Download the <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.1.0/EchoLens-0.1.0-1.dmg">EchoLens 0.1.0 DMG</a>, open it, and drag EchoLens into Applications. The app is signed with Developer ID and notarized by Apple.
      </p>
      <p>
        Open EchoLens from Applications. Use its menu bar controls to grant Microphone and System Audio Recording permissions when prompted.
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>Build from Git</h3>
      <p>
        Clone the repository at tag <code>v0.1.0</code> and run the included build scripts.
      </p>
      <pre><code>git clone --branch v0.1.0 https://github.com/Dtheme/EchoLens.git
cd EchoLens
./Scripts/run.sh debug
./Scripts/build_app.sh release</code></pre>
    </td>
  </tr>
</table>

## Capabilities

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <h3>Per-App Audio Capture and EchoGuard</h3>
      <p>
        System audio is tapped directly via Core Audio Process Tap (<code>CATapDescription</code>) without virtual audio drivers or aggregate device setup. Capture can follow the global mix or bind to a single application so background music and notification sounds stay out of the stream. On loudspeakers, EchoGuard tracks a 500 ms reference envelope and applies 15 ms ramps to suppress speaker bleed while passing local double-talk.
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>Multilingual Arbitration and Overlap Split</h3>
      <p>
        Live channels support automatic bidirectional language arbitration across configurable pairs spanning Chinese, English, Japanese, Korean, French, German, and Spanish, alongside explicit system BCP-47 locales. On-device speaker diarization labels distinct voices in real time, and a local ONNX separation pass recovers overlapping two-speaker speech.
      </p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Click-Through Overlay and Danmaku</h3>
      <p>
        Captions float across spaces and full-screen windows as a subtitle bar or multi-lane scrolling danmaku. Drag the subtitle bar to position it, then pin it so clicks pass through to the app underneath. In normal use, the bar hides when empty, even when pinned, and returns when a new caption arrives. Layout editing offers separate height and corner resize handles. Appearance settings include a fully transparent background and a custom text color.
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>On-Device and Streaming Endpoints</h3>
      <p>
        Once the required speech and translation packs are installed, the default on-device engines can work offline without an API key. Optional cloud services support live audio interpretation or streaming text translation with draft previews, recent speaker context and custom glossaries. Credentials stay in Keychain.
      </p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Screen-Region OCR and Quick Translate</h3>
      <p>
        Multi-display screen capture via <code>ScreenCaptureKit</code> snaps onto any on-screen window or freeform selection, runs layout-aware Vision OCR with paragraph reconstruction without modifying the clipboard, and anchors a streaming translation card beside the selection with an editable OCR source drawer. The standalone Quick Translate window handles typed text, clipboard content, and pasted images under its own engine preference.
      </p>
    </td>
    <td width="50%" valign="top">
      <h3>Document and Subtitle Batch Translation</h3>
      <p>
        Batch translation supports <code>.pdf</code> (digital layout extraction with automatic Vision OCR fallback for scanned pages), <code>.docx</code> (style-preserving OOXML codec), <code>.doc</code>, <code>.rtf</code>, AST-preserving <code>.md</code>, and <code>.txt</code>, with cross-format export to typeset PDF, Word, Markdown, or plain text. Subtitle translation covers <code>.srt</code>, <code>.vtt</code>, and <code>.ass</code>/<code>.ssa</code> with timecode preservation and checks for changed cue tags.
      </p>
    </td>
  </tr>
</table>

## Translation review and saved phrases

These features are available in the source on `main`. Follow the Git build instructions above to try them. The download link still points to the published v0.1.0 build.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/quick-saved-dark.png" />
    <img src="docs/assets/screenshots/quick-saved-light.png" width="620" alt="Quick Translate reuses a saved translation for Push the changes" />
  </picture>
</p>

**Save a preferred translation.** Click the bookmark beside a result in Quick Translate or a screen selection. In Settings → General → Saved Phrases (常用译法), search, edit or delete entries, or turn off reuse. EchoLens stores up to 200 pairs on this Mac, with a limit of 1,000 characters per side. Closing a window or clearing a draft keeps your bookmarks.

An exact match on the source and language direction returns the saved translation without contacting a translation provider. Matching ignores surrounding whitespace and respects case and punctuation. Press **⌘Return** in Quick Translate to request a fresh translation. With a cloud engine selected, this sends the source text to that service.

**Check details before copying.** If a discount changes from 18% to 80%, a note below the result shows the difference. Local checks cover numbers, amounts, percentages, links, email addresses and placeholders. EchoLens leaves the translation intact. Date formats and unit conversions may need human judgment.

**Review documents and subtitles.** Click Review Translation (核对译文) to focus on flagged segments, including missing translations and subtitle tag changes. Edit a row to recheck it. Choose All Segments (全部段落) to return to the full document. Export always covers the whole file.

- Automatic detection ignores URLs, email addresses and code fragments when identifying the language and keeps the original input intact. Pick a direction manually for inputs such as a URL or a number.
- Cloud previews in Quick Translate and screen selections update as text arrives. Copy Translation becomes available once the result is complete. Document translation keeps validated segments and requests repairs for missing or malformed ones.
- On-device document translation reuses repeated source segments within a single job, up to 4,096 entries. EchoLens parses up to two files at once and limits each DOCX archive to 256 MiB of uncompressed content.

See the [quality checks and performance measurements](docs/optimization-report.zh-CN.md) (Chinese).

## Pipeline

<div align="center">
  <img src="docs/assets/architecture.svg" width="880" alt="EchoLens Pipeline" />
</div>

<p>
  Microphone input and scoped system audio run on independent clocks so route changes, temporary silence, or target app restarts on one channel do not interrupt recognition on the other.
</p>

## Session Journaling and Full-Text Search

Live sessions append events to a newline-delimited `.jsonl` write-ahead journal for deterministic crash recovery before compacting into canonical local `.json` and `.md` archives. A zero-dependency SQLite FTS5 index (combining `trigram` and CJK `unicode61` tokenizers) provides sub-word and CJK full-text search across saved transcripts with matched context snippets.

Open **Translation History** (翻译记录) from the EchoLens menu and click the source text of a saved caption to edit it in place. Click a nearby blank area to close an unchanged edit. Unsaved drafts stay open. **Save** updates the source and marks any outdated translation for retranslation. **Retranslate and Save** updates the source and translation together once translation succeeds.

History shows the current source text by default. For entries with source changes, select **Show Changes** (修改记录) to see removed text struck through and the replacement beside it.

You can also star individual captions, add notes, edit translations from the caption’s context menu, correct speaker attribution, and rename sessions. Sessions export individually or in multi-session `.zip` bundles as Markdown (`.md`), plain text (`.txt`), SRT (`.srt`), or WebVTT (`.vtt`), and can be kept permanently or moved to Trash automatically after 7, 30, or 90 days.

## Shortcuts and Gestures

Global hotkeys register via Carbon without requiring macOS Accessibility or Input Monitoring permissions, and every binding can be customized in Settings.

<table width="100%">
  <thead>
    <tr>
      <th align="left">Action</th>
      <th align="left">Default Trigger</th>
      <th align="left">Behavior</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Start or stop live translation</td>
      <td><kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd></td>
      <td>Toggles real-time speech capture and subtitle translation</td>
    </tr>
    <tr>
      <td>Cycle display mode</td>
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>D</kbd></td>
      <td>Switches between subtitle bar, scrolling danmaku, and hidden</td>
    </tr>
    <tr>
      <td>Adjust subtitle bar layout</td>
      <td><kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>L</kbd></td>
      <td>Opens position and size controls for the unpinned subtitle bar</td>
    </tr>
    <tr>
      <td>Toggle history scroll mode</td>
      <td><kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>P</kbd></td>
      <td>Opens or exits the scrollable subtitle history</td>
    </tr>
    <tr>
      <td>Open Echo Quick Translate</td>
      <td><kbd>⌥</kbd> <kbd>Space</kbd></td>
      <td>Opens the quick translation window for text, clipboard content, or <kbd>⌘</kbd><kbd>V</kbd> images</td>
    </tr>
    <tr>
      <td>Screen-region OCR translate</td>
      <td><kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>A</kbd></td>
      <td>Clicks a window or drags a region (hold <kbd>⌥</kbd> to bypass window snap, <kbd>Space</kbd> to pan) for anchored OCR translation</td>
    </tr>
    <tr>
      <td>Document and subtitle translation</td>
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>F</kbd></td>
      <td>Opens the file queue. Press ⌘O to add files and ⌘↩ to translate.</td>
    </tr>
    <tr>
      <td>Translation history</td>
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>H</kbd></td>
      <td>Opens session history to search, edit, or export captions.</td>
    </tr>
    <tr>
      <td>Temporary overlay interaction</td>
      <td>Hold <kbd>⌥ Option</kbd> while hovering</td>
      <td>Scrolls recent caption history, pauses or pins a danmaku line, or copies text</td>
    </tr>
  </tbody>
</table>

**Quick Translate**  Press **Return** to translate immediately. Once the result is complete, Return copies it and closes the window. **⇧⌘C** copies without closing, **Shift–Return** inserts a line break, and **⌘Z** undoes Clear. With clipboard auto-import and a cloud engine enabled, opening an empty window sends unmatched clipboard text or locally recognized image text to the selected service.

**Screen selection**  Click a window or drag to select a region. Hold **Option** to suppress window snapping, hold **Space** while dragging to reposition the selection, or press **Esc** to cancel.

## Development

EchoLens 0.1.0 (build 1) was built with Xcode 27.1 and the macOS 27 SDK. The app runs on macOS 26 or later. The package requires Swift tools 6.2 or later. On the first build, Swift Package Manager downloads FluidAudio and the ONNX Runtime binary.

Open `EchoLens.xcodeproj`, select the `EchoLens` scheme and **My Mac**, then press **⌘R** to run the app or **⌘U** to run its tests. From the repository root, `swift test` runs the tests through Swift Package Manager. To run them through Xcode, use the shared scheme.

```sh
xcodebuild -project EchoLens.xcodeproj -scheme EchoLens -destination 'platform=macOS' test
```

The optional local probe uses fixed samples and installed Apple translation packs. A `downloadable` pair skips its samples until the pack is installed.

```sh
# Installed Apple translation packs only
ECHOLENS_LOCAL_PROBE=1 swift test --no-parallel --filter InstalledTranslationTests

# Local performance benchmarks
ECHOLENS_BENCHMARK=1 swift test -c release --no-parallel --filter Benchmark
```

To build a local app bundle, run `./Scripts/build_app.sh release`. It writes `build/EchoLens.app` and uses your `Apple Development` certificate when available, falling back to ad hoc signing. Set `SIGN_IDENTITY` to reuse a specific certificate across builds.

<details>
<summary><b>Package a signed release</b></summary>

The v0.1.0 DMG is signed with Developer ID and notarized by Apple. This version uses [GitHub Releases](https://github.com/Dtheme/EchoLens/releases) for updates.

To package your own release, set up a `Developer ID Application` certificate and a `notarytool` keychain profile. The example uses the version and build number from v0.1.0. Increase the build number for each new release.

```sh
SIGN_IDENTITY='Developer ID Application: Team Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE='EchoLensNotary' \
ECHO_LENS_VERSION=0.1.0 ECHO_LENS_BUILD=1 \
./Scripts/package_release.sh
```

The script signs the app and DMG, submits the DMG to Apple, then staples and verifies the ticket. For the example above, upload `build/releases/EchoLens-0.1.0-1.dmg` to your release. To enable in-app update checks in your build, set both `ECHO_LENS_UPDATE_MANIFEST_URL` and `ECHO_LENS_RELEASE_PAGE` to public HTTPS URLs before packaging, then publish the generated JSON at the manifest URL.

</details>

<details>
<summary><b>Checking per-app audio capture</b></summary>

Choose an app under **Settings → Audio**, then open **Settings → General → Pre-Meeting Check** to see its audio level alongside the microphone level. Browser capture includes all audible tabs in the selected browser.

With Chrome selected, the system audio meter detected Chrome while Chrome and Safari were playing. It fell silent when only Safari was playing. When Safari is the target, EchoLens reports any shared WebKit audio it cannot attribute to Safari and keeps the selected scope. The remaining Safari and conferencing-app checks are listed in the [audio verification checklist](docs/development-plan.md).

</details>

## License

EchoLens is released under the [MIT License](LICENSE). Third-party component licenses and model notices are documented in [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) and [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt).
