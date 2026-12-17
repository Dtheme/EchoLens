<div align="center">

<img src="Assets/EchoAppIcon.png" width="84" height="84" alt="EchoLens" />

# EchoLens

<p>
  Live bilingual captions for meetings and videos on your Mac.<br />
  Translate screenshots with on-device OCR and read PDFs, Word documents, and subtitles side by side.
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/tag/v0.1.0-build.3"><img src="https://img.shields.io/badge/release-v0.1.0-18181B?style=flat-square&labelColor=27272A" alt="Release v0.1.0" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/macOS-26%2B-18181B?style=flat-square&labelColor=27272A" alt="macOS 26+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18181B?style=flat-square&labelColor=27272A" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.1.0-build.3/EchoLens-0.1.0-3.dmg"><b>Download v0.1.0 (build 3)</b></a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#installation">Installation</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#capabilities">Capabilities</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#translation-review-and-saved-phrases">Review</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#shortcuts-and-gestures">Shortcuts</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="#development">Development</a>
  &nbsp;&nbsp;&nbsp;&nbsp;
  <a href="README.zh-CN.md">简体中文</a>
</p>

</div>

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-narrow-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/gallery-narrow-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/gallery-wide-dark.webp" />
    <img src="docs/assets/screenshots/gallery-wide-light.webp" width="880" alt="EchoLens menu bar, live bilingual captions, Quick Translate, and screen translation with a sample museum visit" />
  </picture>
</p>

**v0.1.0 build 3** lets you translate screenshots in place, double-click to edit [document translations](#document-and-subtitle-translation), and [find shortcuts](#shortcuts-and-gestures) by action or key combination. Screenshots use sample data.

## Installation

EchoLens requires **macOS 26** or later. The Release build includes both Apple silicon (`arm64`) and Intel (`x86_64`) in the app and its bundled ONNX Runtime. Apple silicon has been tested. On a Tahoe-compatible Intel Mac, local transcription depends on the speech models Apple makes available for the device and language. End-to-end testing on a physical Intel Mac is pending. [Compatible Macs](https://support.apple.com/en-us/122867) · [Apple SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber)

### Install the signed release

Download [EchoLens v0.1.0 (build 3)](https://github.com/Dtheme/EchoLens/releases/download/v0.1.0-build.3/EchoLens-0.1.0-3.dmg), open the DMG, and drag EchoLens into Applications. This release is signed with Developer ID and notarized by Apple. Grant microphone, system audio, or screen recording access as you use each feature.

### Build from source

[Download the build 3 source](https://github.com/Dtheme/EchoLens/archive/refs/tags/v0.1.0-build.3.zip) for the code used in the DMG.

With Xcode installed, run these commands to build and open the current version on `main`.

```sh
git clone --branch main https://github.com/Dtheme/EchoLens.git
cd EchoLens
./Scripts/build_app.sh release
open build/EchoLens.app
```

For development, use `./Scripts/run.sh debug` from the repository root instead. It builds a debug version and restarts EchoLens. Both builds write to `build/EchoLens.app`.

## Capabilities

- **Meetings and videos.** Transcribe the microphone and system audio together, or limit system audio to one app. No virtual audio driver is required. EchoGuard can reduce speaker bleed into the microphone.
- **Two-way translation.** Choose a language pair including Chinese, English, Japanese, Korean, French, German, or Spanish, or select a specific speech locale. On-device models can distinguish speakers and attempt to separate two overlapping voices.
- **Floating captions.** Display a subtitle bar or scrolling captions across desktops and full-screen apps. Adjust the position, size, text color, and background opacity. Pin the bar to let clicks pass through. It hides when empty.
- **Local and cloud engines.** The default engines work offline without an API key once speech and translation packs are installed. Optional services offer live audio interpretation or streaming text translation with recent context and custom glossaries. Keys stay in Keychain.
- **Quick Translate and screen capture.** Type, paste an image, or select a window or region on any display. Copy translated text or a full-resolution image with the translation in place. OCR and image rendering run locally. Quick Translate remembers its own engine.
- **Documents and subtitles.** Batch translate PDF, DOCX, DOC, RTF, Markdown, and TXT files, with automatic OCR for scanned PDFs. Export to PDF, Word, Markdown, or plain text. SRT, VTT, ASS, and SSA subtitles keep their timing.

## Document and subtitle translation

Press **⌃⇧F**, drop in a file, and press **⌘↩** to translate. One file opens in the reader. Drop more files into the sidebar to queue them for the next run. If you stop midway, keep the file in the queue and use the same settings to resume from the untranslated passages.

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/document-compact-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/document-compact-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/document-detail-dark.webp" />
    <img src="docs/assets/screenshots/document-detail-light.webp" width="880" alt="EchoLens bilingual document reader with English and Chinese paragraphs aligned and a chapter scrubber below" />
  </picture>
</p>

- **Read side by side.** Narrow windows stack each translation below its source. In translation-only mode, hold **⌥** and hover over a paragraph to see the original. Click a paragraph number to pin the pair and jump back to it later.
- **Find and review.** Click the filename to jump to a heading, PDF page, or subtitle timestamp. Click the Finder icon in the toolbar to reveal the original file. **⌘F** searches both languages. Review Translation (核对译文) shows number differences, missing translations, and subtitle tag changes in context. Double-click where you want to edit a translation. Click away or press **⌘↩** to keep your changes, or press **Esc** to cancel. Right-click to restore the machine translation.
- **Export.** Press **⌘S** to choose the current file or all ready files, the format, and the order of the languages. Reading preferences stay separate from export settings. PDF output reflows the text. Untranslated passages keep their original text.

<details>
<summary>Preview the document and subtitle import window</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/document-import-dark.webp" />
    <img src="docs/assets/screenshots/document-import-light.webp" width="720" alt="EchoLens file import window showing PDF, DOC, DOCX, RTF, Markdown, TXT, SRT, VTT, ASS and SSA support" />
  </picture>
</p>

</details>

## Translation review and saved phrases

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/quick-saved-dark.png" />
    <img src="docs/assets/screenshots/quick-saved-light.png" width="620" alt="Quick Translate reuses a saved translation for Push the changes" />
  </picture>
</p>

**Save a preferred translation.** Click the bookmark beside a result in Quick Translate, or choose Save as Preferred Translation (保存为常用译法) from the lower-left menu on a screen selection. In Settings → General → Saved Phrases (常用译法), search, edit or delete entries, or turn off reuse. EchoLens stores up to 200 pairs on this Mac, with a limit of 1,000 characters per side. Closing a window or clearing a draft keeps your bookmarks.

An exact match on the source and language direction returns the saved translation without contacting a translation provider. Matching ignores surrounding whitespace and respects case and punctuation. Press **⌘Return** in Quick Translate to request a fresh translation. With a cloud engine selected, this sends the source text to that service.

**Check details before copying.** If a discount changes from 18% to 80%, EchoLens [flags the difference](docs/assets/screenshots/quick-review-light.png) below the result. Local checks cover numbers, amounts, percentages, links, email addresses and placeholders. EchoLens leaves the translation intact. Date formats and unit conversions may need human judgment.

- Automatic detection ignores URLs, email addresses and code fragments when identifying the language and keeps the original input intact. Pick a direction manually for inputs such as a URL or a number.
- Cloud previews in Quick Translate and screen selections update as text arrives. Press Return to copy the completed translation. Document translation keeps validated segments and requests repairs for missing or malformed ones.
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

In **Settings → Shortcuts**, search by action name or key combination. Click a key combination on the right to change a global shortcut. Window-specific shortcuts are grouped by feature for reference. Global shortcuts use Carbon and require no Accessibility or Input Monitoring permissions.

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
      <td>Open the document window. Press ⌘O to add files, ⌘↩ to translate, and ⌘S to export.</td>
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

**Quick Translate**  Drag anywhere in the window to move it. It reopens at the last position. Click the source text to edit, double-click a word to select it, or hold **Shift** while dragging to select text. Press **Return** to translate immediately. Once the result is complete, Return copies it and closes the window. **⇧⌘C** copies without closing, and **Shift–Return** inserts a line break. Use **⌘V** to paste text or an image, **Delete** to remove the image and **⌘Z** to undo. With clipboard auto-import and a cloud engine enabled, opening an empty window sends unmatched clipboard text or locally recognized image text to the selected service.

**Screen selection**  Click a window or drag to select a region. Hold **Option** to suppress window snapping, hold **Space** while dragging to reposition the selection, or press **Esc** to cancel.

- **Screen recording access.** Open System Settings from the permission card. Drag EchoLens from the card into the Screen & System Audio Recording list or use the **+** button. If EchoLens is already listed, switch it on. Once access is confirmed, click **Start Capture**.
- **Copy.** The lower row is selected by default. Press **Return** as soon as the text is ready to copy it and close the card. Press **↑** to select the translated image, then **Return** when ready to copy a full-resolution PNG. **↓** returns to text. **⌘C** copies highlighted text or the selected row and keeps the card open. **⇧⌘C** copies the translation as text and keeps the card open.
- **Compare.** Double-click the translated image or press **Space** in the results to enlarge it. Hold **Option** to see the original and press **Esc** to return. EchoLens tries to preserve icons, type size and backgrounds even in screenshots within screenshots. Longer translations wrap into nearby blank space. A partial image shows how many blocks kept their original text because of uncertain recognition, limited space or a complex background. You can still copy the text even if no translation fits safely.
- **Edit.** Click the original screenshot at the top of the card or press **⌘E** to edit the recognized text. Translation starts after a short pause or immediately with **⌘Return**. You can also click the translation itself to make a one-time correction. Press **⌘Return** to apply it and redraw the image or **Esc** to discard the edit. Use the lower-left menu to capture again or copy the source.

## Development

The current source has been built and tested with Xcode 27.1 and Swift 6.4. The app runs on macOS 26 or later. The package requires Swift tools 6.2 or later. On the first build, Swift Package Manager downloads FluidAudio and the ONNX Runtime binary.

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
ECHO_LENS_VERSION=0.1.0 ECHO_LENS_BUILD=3 \
./Scripts/package_release.sh
```

The script signs the app and DMG, submits the DMG to Apple, then staples and verifies the ticket. For the example above, upload `build/releases/EchoLens-0.1.0-3.dmg` to your release. To enable in-app update checks in your build, set both `ECHO_LENS_UPDATE_MANIFEST_URL` and `ECHO_LENS_RELEASE_PAGE` to public HTTPS URLs before packaging, then publish the generated JSON at the manifest URL.

</details>

<details>
<summary><b>Checking per-app audio capture</b></summary>

Choose an app under **Settings → Audio**, then open **Settings → General → Pre-Meeting Check** to see its audio level alongside the microphone level. Browser capture includes all audible tabs in the selected browser.

With Chrome selected, the system audio meter detected Chrome while Chrome and Safari were playing. It fell silent when only Safari was playing. When Safari is the target, EchoLens reports any shared WebKit audio it cannot attribute to Safari and keeps the selected scope. The remaining Safari and conferencing-app checks are listed in the [audio verification checklist](docs/development-plan.md).

</details>

## License

EchoLens is released under the [MIT License](LICENSE). Third-party component licenses and model notices are documented in [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) and [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt).
