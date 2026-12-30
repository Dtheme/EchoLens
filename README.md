<div align="center">

# EchoLens

<p>Live bilingual captions for Mac. Translate text, screenshots and documents.</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/tag/v0.2.0"><img src="https://img.shields.io/badge/release-v0.2.0-18181B?style=flat-square&labelColor=27272A" alt="EchoLens 0.2.0 build 5" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/macOS-26%2B-18181B?style=flat-square&labelColor=27272A" alt="macOS 26+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18181B?style=flat-square&labelColor=27272A" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/EchoLens-0.2.0-5.dmg"><b>Download</b></a>
  ·
  <a href="#installation">Install</a>
  ·
  <a href="#quick-actions-and-plugins">Plugins</a>
  ·
  <a href="#shortcuts-and-gestures">Shortcuts</a>
  ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

</div>

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/gallery-narrow-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/demo/gallery-narrow-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/gallery-wide-dark.webp" />
    <img src="docs/assets/screenshots/demo/gallery-wide-light.webp" width="880" alt="Japanese and English captions follow Misaki and James as they discuss why shoppers abandon their carts. Quick Translate renders a Japanese follow-up in Chinese. The reader pairs a passage on planning from Ray Dalio’s Principles with its Chinese translation." />
  </picture>
</p>

## Installation

EchoLens requires **macOS 26** or later. The Release build includes both Apple silicon (`arm64`) and Intel (`x86_64`) in the app and its bundled ONNX Runtime. Apple silicon has been tested. On a Tahoe-compatible Intel Mac, local transcription depends on the speech models Apple makes available for the device and language. End-to-end testing on a physical Intel Mac is pending. [Compatible Macs](https://support.apple.com/en-us/122867) · [Apple SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber)

### Install the signed release

Download [EchoLens v0.2.0 (build 5)](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/EchoLens-0.2.0-5.dmg), open the DMG, and drag EchoLens into Applications. This release is signed with Developer ID and notarized by Apple. Grant microphone, system audio, or screen recording access as you use each feature.

### Build from source

[Download the source for EchoLens 0.2.0 (build 5)](https://github.com/Dtheme/EchoLens/archive/refs/tags/v0.2.0.zip). The app code matches the signed DMG.

With Xcode installed, run these commands to build and open the latest version on `main`.

```sh
git clone --branch main --depth 1 https://github.com/Dtheme/EchoLens.git
cd EchoLens
./Scripts/build_app.sh release
open build/EchoLens.app
```

For development, use `./Scripts/run.sh debug` from the repository root instead. It builds a debug version and restarts EchoLens. Both builds write to `build/EchoLens.app`.

The interface follows your macOS language preference for EchoLens. It supports Simplified Chinese, English, Japanese, Korean, French, German, and Spanish. Changing the interface language leaves your speech recognition and translation settings unchanged.

## Capabilities

- **Live captions.** Press **⌥⌘T** to start or stop. Transcribe your microphone and system audio together, or capture audio from a single app. EchoGuard helps keep speaker audio out of the microphone transcript.
- **Two-way translation.** Choose a language pair or specify a speech locale. Supported languages include Chinese, English, Japanese, Korean, French, German and Spanish. On-device models can identify speakers and attempt to separate two overlapping voices.
- **Floating captions.** Press **⌃⇧D** to cycle between a subtitle bar, scrolling captions and hidden captions. In **Settings → Appearance → Live captions**, preview styles, adjust colors and position, or try different scrolling speeds and lane counts. Clicks on caption text pass through to the app underneath by default. Pin the bar to lock its position and keep captions visible.
- **Local and cloud engines.** The default engines work offline once you install speech and translation packs. They require no API key. Optional cloud services offer live interpretation or streaming text translation with recent context and custom glossaries. Keys stay in Keychain.
- **[Quick Translate and screenshots](#quick-translate-and-screenshots).** Press **⌥ Space** to type or extract text from an image. Press **⇧⌘A** to capture a window or region and copy a translated image or its text.
- **[Documents and subtitles](#document-and-subtitle-translation).** Press **⌃⇧F** to open PDF, DOCX, DOC, RTF, Markdown or TXT files. EchoLens recognizes text in scanned PDFs and preserves timing in SRT, VTT, ASS and SSA subtitles.

## Quick Translate and screenshots

### Quick Translate

Press **⌥ Space** to open Quick Translate. Click the source to edit, double-click a word to select it or hold **Shift** while dragging to select text. Drag anywhere to move the window. It reopens where you left it.

- Press **Return** to translate immediately. When the translation is ready, press **Return** to copy it and close the window.
- Type `(128+72)*0.85` to see **170**. Press **Return** to copy the number. For `Total: 128 × 2`, the translation and **256** appear in separate rows. Use **↑ ↓** to select a result and **⇧⌘C** to copy it without closing the window.
- Press **Shift–Return** for a line break, **⌘V** to paste text or an image, **Delete** to remove the image and **⌘Z** to undo. In multiline text, use **↑** at the start or **↓** at the end to select a result.
- When the window opens or the input is empty, press **/** to search commands, apps and files. Press **Return** to open a result, **⌘R** to reveal a file in Finder, **Option–Return** to add it for translation or **Esc** to return to the draft. Choose **Settings → General → Show first → Search** to start in search mode.
- In **Settings → Plugins**, toggle Calculator, File Search and App Search independently. Under **File Search → Allowed Folders**, select Desktop, Documents or Downloads. EchoLens searches names in the Spotlight index. Deselecting a folder excludes its results and keeps the macOS permission.
- Quick Translate remembers its own engine. An empty window imports clipboard content by default and selects the imported text. Turn this off in **Settings → General → Quick Translate**. Results marked as copied from EchoLens skip automatic import. You can still paste them with **⌘V**. Opening in Search skips clipboard import.
- Standalone calculations run locally. If you choose a cloud engine, it receives text for translation, including clipboard text or locally recognized image text, when no saved phrase matches.

### Quick actions and plugins

EchoLens 0.2.0 adds plugins. Press **⌥ Space** to calculate, find files or open apps. Install extra plugins or turn a task you repeat into your own command.

<details>
<summary>Use plugins, install updates and change icons</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/plugins-en-dark.png" />
  <img src="docs/assets/screenshots/plugins-en-light.png" width="680" alt="The plugin library shows the built-in tools and three optional plugins after installation." />
</picture>

In **Settings → Plugins**, press **⌘F** to search by name or command. Click a card to see its settings, shortcuts and examples. Press Return to open a single match or **⌘[** to go back. Built-in plugins let you set calculator precision, limit file results to translatable documents and match apps by name prefix.

In File Search, choose Desktop, Documents and Downloads independently. If you need broader access, **Select All and Open Settings…** selects all three folders and opens Full Disk Access. You decide whether to grant permission in [macOS System Settings](https://support.apple.com/guide/security/secddd1d86a6/web). You can deselect individual folders at any time.

Download [Timestamp & Date](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/SwiftTime-1.1.3.elpk), [Web Browser](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/GoBrowser-1.1.3.elpk) or [Developer Tools](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/RustTools-1.1.3.elpk). Each plugin installs separately. See the [command examples](docs/plugins/README.md).

Once enabled, try `/ts 1700000000000` to convert a timestamp or `/json {"id":42}` to format JSON. Type `/open example.com` or `/google C++ tutorials` and press **Return** to use your default browser.

- Double-click a trusted `.elpk` file to review its version and commands. You can also drag packages or extracted folders into the plugin library or choose **Import or Update…**. New plugins start disabled. They run outside the sandbox, so check the source before enabling them.
- EchoLens keeps a copy in `~/Library/Application Support/EchoLens/Plugins/`. You can remove the download. [Importing a newer version](docs/plugins/IMPORT.md) keeps compatible settings and asks for trust again if the plugin is enabled.
- Click the icon on a plugin’s detail page to choose an image. EchoLens saves a thumbnail on your Mac and keeps it across updates. Click again to replace it or restore the default.

</details>

<details>
<summary>Use AI to build a plugin you’ll love</summary>

Describe what you want to type, what you want back and which result you usually copy. You could scale recipes, convert seconds to timestamps for editing or reformat meeting notes to fit your own template.

[Download the skill](https://github.com/Dtheme/EchoLens/releases/download/v0.2.0/echolens-plugin.zip) and unzip it. Give a coding agent that can edit files and run commands the entire [echolens-plugin folder](Skills/echolens-plugin) and ask it to read [SKILL.md](Skills/echolens-plugin/SKILL.md). In Codex, you can also [install the skill](https://developers.openai.com/codex/skills/) at `~/.agents/skills/echolens-plugin/` and invoke `$echolens-plugin`. You don’t need to build EchoLens.

> Build a duration converter. When I type `/duration 3661`, show `01:01:01` first and `1 hour 1 minute 1 second` below it. Let me turn off the second row in settings and copy the selected row with Return. Use Swift and keep calculations local. Test zero, negative values and durations over a day. Give me the source and an importable `.elpk`.

The skill includes Swift, Go and Rust starters, tests and a local packager. Development requires a Mac, Python 3.9+ and the compiler for your language. Review the source before building. Double-click the package, confirm the import and enable the plugin. Press **⌥ Space**, type your command and use **↑ ↓** and **Return** to copy a result.

Previews run as you type. Protocol v1 supports text results and two browser actions. Ad hoc signing works for local development. Public distribution of native code requires separate signing and notarization work. See the [development guide](docs/plugins/DEVELOPMENT.md) and [API reference](docs/plugins/API.md).

</details>

In **Settings → Appearance → Quick Translate**, preview translation, search and calculation results as you adjust colors, opacity, corner radius, border width and font size. Choose **Default** for the original look or **Custom** to return to your last edits. You can also hide the Echo icon beside the input independently.

### Screenshot translation

Press **⇧⌘A**, then click a window or drag to select a region. Hold **Option** to disable window snapping, hold **Space** to move the selection or press **Esc** to cancel.

EchoLens recognizes text and renders the translated image on your Mac. **Copy the text as soon as it appears.** The image renders separately.

- **Copy.** The text row starts selected. Press **↑** for the image or **↓** for the text. **Return** copies the selected result and closes the card. Images keep their original dimensions as PNGs. **⌘C** copies highlighted text or the selected row without closing. **⇧⌘C** always copies the translation as text.
- **Compare.** Double-click the translated image or press **Space** to zoom. Hold **Option** to see the original and press **Esc** to return. EchoLens tries to preserve icons, type size and backgrounds, even in nested screenshots. Uncertain recognition, limited space or complex backgrounds can leave some blocks untranslated. The card shows their count.
- **Edit.** Click the source image or press **⌘E** to correct recognized text. Translation restarts after a short pause. Click the translation to revise it, then press **⌘Return** to redraw the image or **Esc** to cancel.
- **Screen recording access.** Drag EchoLens from the permission guide into **Screen & System Audio Recording** in System Settings. If EchoLens is already listed, turn on its switch.

## Document and subtitle translation

Press **⌃⇧F**, drop in a file, and press **⌘↩** to translate. One file opens in the reader. Drop more files into the sidebar to queue them for the next run. If you stop midway, keep the file in the queue and use the same settings to resume from the untranslated passages.

<p align="center">
  <picture>
    <source media="(max-width: 700px) and (prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/document-compact-dark.webp" />
    <source media="(max-width: 700px)" srcset="docs/assets/screenshots/demo/document-compact-light.webp" />
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/document-detail-dark.webp" />
    <img src="docs/assets/screenshots/demo/document-detail-light.webp" width="880" alt="English excerpts from Ray Dalio’s Principles paired with Chinese translations. A missed train illustrates the difference between an immediate cause and a root cause." />
  </picture>
</p>

- **Read.** Choose side-by-side, interleaved, translation-only or source-only view. Narrow windows stack each pair. Hold **Option** over a paragraph to reveal the other language or highlight a bilingual pair. Click a paragraph number to pin it.
- **Find.** Click the filename to jump to a heading, PDF page or subtitle timestamp. Press **⌘F** to search both languages. Click the Finder icon to reveal the source file.
- **Review.** Check number differences, missing translations and subtitle tags in **Review Translation** (核对译文). Double-click where you want to edit. Click away or press **⌘Return** to save, or press **Esc** to cancel. Right-click to restore the machine translation.
- **Export.** Press **⌘S** to select the current file or all ready files. Export documents as PDF, Word, Markdown or plain text. Choose the languages and their order independently of the reading view. PDFs reflow and untranslated passages keep their source text.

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
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/demo/quick-saved-dark.png" />
    <img src="docs/assets/screenshots/demo/quick-saved-light.png" width="620" alt="Quick Translate uses the saved Chinese translation 弃购率 for Cart abandonment rate." />
  </picture>
</p>

**Save a preferred translation.** Click the bookmark beside a result in Quick Translate, or choose **Save Translation** (保存为常用译法) from the lower-left menu on a screen selection. In **Settings → General → Saved Translations** (常用译法), search, edit or delete entries, or turn off reuse. EchoLens stores up to 200 pairs on this Mac, with a limit of 1,000 characters per side. Closing a window or clearing a draft keeps your bookmarks.

An exact match on the source and language direction returns the saved translation without contacting a translation provider. Matching ignores surrounding whitespace and respects case and punctuation. Press **⌘Return** in Quick Translate to request a fresh translation. With a cloud engine selected, this sends the source text to that service.

**Check details before copying.** If the original says cart abandonment fell by 18% and the translation says 80%, EchoLens [flags the difference](docs/assets/screenshots/demo/quick-review-light.png) below the result. Local checks cover numbers, amounts, percentages, links, email addresses and placeholders. EchoLens leaves the translation intact. Date formats and unit conversions may need human judgment.

- Automatic detection ignores URLs, email addresses and code fragments when identifying the language and keeps the original input intact. Pick a direction manually for inputs such as a URL or a number.
- Cloud previews in Quick Translate and screen selections update as text arrives. Press Return to copy the completed translation. Document translation keeps validated segments and requests repairs for missing or malformed ones.
- On-device document translation reuses repeated source segments within a single job, up to 4,096 entries. EchoLens parses up to two files at once and limits each DOCX archive to 256 MiB of uncompressed content.

## Pipeline

<div align="center">
  <img src="docs/assets/architecture.svg" width="880" alt="EchoLens Pipeline" />
</div>

<p>
  Microphone input and scoped system audio run on independent clocks so route changes, temporary silence, or target app restarts on one channel do not interrupt recognition on the other.
</p>

## Session Journaling and Full-Text Search

Automatic session saving is off by default. To keep transcripts, enable **Save sessions automatically** (自动保存会话) under **Settings → General → Session History**. Press **⌃⇧H** to search saved captions across sessions and read matches in context.

With saving enabled, EchoLens writes a local `.jsonl` journal for crash recovery. It archives completed sessions as `.json` and `.md` files and indexes them locally with SQLite FTS5.

Open **History** (翻译记录) from the EchoLens menu and click the source text of a saved caption to edit it in place. Click a nearby blank area to close an unchanged edit. Unsaved drafts stay open. **Save** updates the source and marks any outdated translation for retranslation. **Retranslate and Save** updates the source and translation together once translation succeeds.

History shows the current source text by default. For entries with source changes, select **Edit History** (修改记录) to see removed text struck through and the replacement beside it.

You can also star individual captions, add notes, edit translations from the caption’s context menu, correct speaker attribution, and rename sessions. Sessions export individually or in multi-session `.zip` bundles as Markdown (`.md`), plain text (`.txt`), SRT (`.srt`), or WebVTT (`.vtt`), and can be kept permanently or moved to Trash automatically after 7, 30, or 90 days.

## Shortcuts and Gestures

In **Settings → Shortcuts**, search by action or key combination. Click a shortcut on the right to customize one of the eight global actions below. Window-specific shortcuts appear in groups for reference. Global shortcuts need no Accessibility or Input Monitoring permission.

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
      <td>Translate a screenshot</td>
      <td><kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>A</kbd></td>
      <td>Click a window or drag to select a region. Hold <kbd>⌥</kbd> to disable snapping or <kbd>Space</kbd> to move the selection.</td>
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
      <td>Move an unpinned subtitle bar</td>
      <td>Hover over the bar</td>
      <td>Drag the Echo logo in the upper-left corner to move the bar</td>
    </tr>
    <tr>
      <td>Review an unpinned subtitle bar</td>
      <td>Hold <kbd>⌥ Option</kbd> and hover</td>
      <td>Scroll through recent captions</td>
    </tr>
    <tr>
      <td>Pause a scrolling caption</td>
      <td>Hover over the caption</td>
      <td>Pin the paused line or copy its text</td>
    </tr>
  </tbody>
</table>

## Development

The current source has been built and tested with Xcode 27.1 and Swift 6.4. The app runs on macOS 26 or later. The package requires Swift tools 6.2 or later. On the first build, Swift Package Manager downloads FluidAudio and the ONNX Runtime binary.

Open `EchoLens.xcodeproj`, select the `EchoLens` scheme and **My Mac**, then press **⌘R** to run the app or **⌘U** to run its tests. From the repository root, `swift test` runs the tests through Swift Package Manager. To run them through Xcode, use the shared scheme.

```sh
xcodebuild -project EchoLens.xcodeproj -scheme EchoLens -destination 'platform=macOS' test
```

To build a local app bundle, run `./Scripts/build_app.sh release`. It writes `build/EchoLens.app` and uses your `Apple Development` certificate when available, falling back to ad hoc signing. Set `SIGN_IDENTITY` to reuse a specific certificate across builds.

<details>
<summary><b>Package a signed release</b></summary>

The v0.2.0 DMG is signed with Developer ID and notarized by Apple. This version uses [GitHub Releases](https://github.com/Dtheme/EchoLens/releases) for updates.

To package your own release, set up a `Developer ID Application` certificate and a `notarytool` keychain profile. The example uses the version and build number from v0.2.0. Increase the build number for each new release.

```sh
SIGN_IDENTITY='Developer ID Application: Team Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE='EchoLensNotary' \
ECHO_LENS_VERSION=0.2.0 ECHO_LENS_BUILD=5 \
./Scripts/package_release.sh
```

The script signs the app and DMG, submits the DMG to Apple, then staples and verifies the ticket. For the example above, upload `build/releases/EchoLens-0.2.0-5.dmg` to your release. To enable in-app update checks in your build, set both `ECHO_LENS_UPDATE_MANIFEST_URL` and `ECHO_LENS_RELEASE_PAGE` to public HTTPS URLs before packaging, then publish the generated JSON at the manifest URL.

</details>

<details>
<summary><b>Check the audio level of one app</b></summary>

Choose an app under **Settings → Audio**, then open **Settings → General → Pre-Meeting Check** to see its audio level alongside the microphone level. Browser capture includes all audible tabs in the selected browser.

When Safari is the target, EchoLens reports any shared WebKit audio it cannot attribute to Safari and keeps the selected scope.

</details>

## License

EchoLens is released under the [MIT License](LICENSE). Third-party component licenses and model notices are documented in [Resources/FluidAudio-Licenses.txt](Resources/FluidAudio-Licenses.txt) and [Resources/OverlapSeparation-Licenses.txt](Resources/OverlapSeparation-Licenses.txt).
