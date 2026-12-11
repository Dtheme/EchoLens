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
    <img src="docs/assets/screenshots/live-captions.webp" width="750" alt="Live bilingual captions from the microphone and system audio" />
  </picture>
</p>

<p align="center">
  <img src="docs/assets/screenshots/menu-bar.webp" width="252" alt="EchoLens menu bar with both audio channels active" />
  &ensp;
  <picture>
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/session-detail-compact.webp" />
    <img src="docs/assets/screenshots/session-history.webp" width="546" alt="Session history with original speech and translations" />
  </picture>
</p>

<p>
  <picture>
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/document-translation-compact.webp" />
    <img align="left" src="docs/assets/screenshots/document-translation.webp" width="520" alt="Document translation of an excerpt from chapter IX of Benjamin Franklin’s Autobiography, with the English text and a Chinese translation" />
  </picture>
</p>

<p align="right">
  <img src="docs/assets/screenshots/region-translation.webp" width="284" alt="Recognized English text from a screen selection and its Chinese translation" />
</p>

<p align="right">
  <img src="docs/assets/screenshots/quick-translate.webp" width="284" alt="Quick Translate showing an English sentence and its Chinese translation" />
</p>

<p align="right">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/brand-dark.webp" />
    <img src="docs/assets/screenshots/brand-light.webp" width="132" alt="EchoLens" />
  </picture>
</p>

<br clear="all" />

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
        Speech recognition and translation run locally on the Mac by default without network access or API credentials. External services connect through bidirectional streaming audio interpretation protocols or standard streaming text translation endpoints with fast draft previews, 10-line speaker context, custom glossaries, and Keychain-stored keys.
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
        Batch translation supports <code>.pdf</code> (digital layout extraction with automatic Vision OCR fallback for scanned pages), <code>.docx</code> (style-preserving OOXML codec), <code>.doc</code>, <code>.rtf</code>, AST-preserving <code>.md</code>, and <code>.txt</code>, with cross-format export to typeset PDF, Word, Markdown, or plain text. Subtitle translation covers <code>.srt</code>, <code>.vtt</code>, and <code>.ass</code>/<code>.ssa</code> while preserving timecodes and cue tags.
      </p>
    </td>
  </tr>
</table>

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
      <td><kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>S</kbd></td>
      <td>Clicks a window or drags a region (hold <kbd>⌥</kbd> to bypass window snap, <kbd>Space</kbd> to pan) for anchored OCR translation</td>
    </tr>
    <tr>
      <td>Temporary overlay interaction</td>
      <td>Hold <kbd>⌥ Option</kbd> while hovering</td>
      <td>Scrolls recent caption history, pauses or pins a danmaku line, or copies text</td>
    </tr>
  </tbody>
</table>

## Development

Use Xcode with the macOS 26 SDK or later and Swift 6.2 or later.

Open `EchoLens.xcodeproj`, select the `EchoLens` scheme with `My Mac`, and press <kbd>⌘</kbd><kbd>R</kbd> to launch Debug or <kbd>⌘</kbd><kbd>U</kbd> to run the test suite. Both the Xcode project and `Package.swift` (`swift test`) compile directly against `Sources/EchoLens` and `Tests/EchoLensTests`.

```sh
xcodebuild -project EchoLens.xcodeproj -scheme EchoLens -destination 'platform=macOS' test
```

`Scripts/build_app.sh` prefers a local `Apple Development` certificate when available (or an explicit `SIGN_IDENTITY` environment variable) so macOS preserves Microphone, System Audio, and Screen Recording permissions across rebuilds.

<details>
<summary><b>Release Packaging and Notarization</b></summary>

<br />

`Scripts/package_release.sh` signs the Hardened Runtime release bundle with `Developer ID Application`, packages the UDZO DMG, submits it to Apple `notarytool`, staples the notarization ticket, and generates an optional HTTPS update manifest JSON:

```sh
SIGN_IDENTITY='Developer ID Application: Team Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE='EchoLensNotary' \
ECHO_LENS_VERSION=0.1.0 ECHO_LENS_BUILD=1 \
./Scripts/package_release.sh
```

Configure the `notarytool` keychain profile before running. Artifacts are written to `build/releases/`. To enable update checks, set both `ECHO_LENS_UPDATE_MANIFEST_URL` and `ECHO_LENS_RELEASE_PAGE` to public HTTPS URLs and publish the generated JSON at the manifest URL.

</details>

<details>
<summary><b>Verification Notes and v1.0 Roadmap</b></summary>

<br />

- **Pre-Meeting Check**: Available under *Settings &gt; General* to test microphone input levels, scoped application audio levels, and sample translation. Diagnostic reports support preview, redaction, and export.
- **Scoped Audio and Recovery**: Verify with two concurrent audio-playing processes that captions appear exclusively for the selected application, and that interrupting one input logs pause and resume markers without halting the second stream.
- **Path to v1.0**: Ongoing work covers shared WebKit audio process attribution for Safari and extended dual-source recovery testing across native conferencing clients; see [docs/development-plan.md](docs/development-plan.md).

</details>

## License

EchoLens is released under the [MIT License](LICENSE). Third-party component licenses and model notices are documented in [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) and [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt).
