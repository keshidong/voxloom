# Voxloom

**Offline dictation · Your data stays on your Mac · No telemetry**

[简体中文](README.md) · English

Voxloom is a Chinese and English dictation app for Apple Silicon Macs. Hold a shortcut to speak, then release it to insert the transcript into the active input field.

After downloading the required models, dictation, audio review, and voice isolation work offline. Voxloom processes recordings, transcripts, and any window context used for audio review on your Mac.

## Install

Download `Voxloom-release-arm64.dmg` from GitHub Releases, open it, and drag Voxloom into Applications. Requires macOS 14 or later. [Download the installer](https://github.com/keshidong/voxloom/releases/latest)

### First-launch permissions

https://github.com/user-attachments/assets/ba8e347f-90a5-4c69-8527-2a99a8ff8b53

[Download the 27-second setup and dictation demo (MP4)](docs/media/voxloom-onboarding.mp4?raw=true)

<img src="docs/images/voxloom-permission-guide.png" width="380" alt="The current Voxloom permission guide with Accessibility and Microphone cards">

Choose **Enable Accessibility** (启用辅助功能) in the floating bar to open the guide. You can grant the two permissions in either order.

To dictate into a Voxloom draft, hold the waveform button or hold **Fn** while a Voxloom window has focus. Clicking the waveform or pressing the shortcut for the first time opens the microphone prompt. Allow access, then press and hold again to record. Global shortcuts and insertion into other apps use Accessibility permission.

1. **Accessibility.** Choose **Open System Settings** (打开系统设置), drag the Accessibility card from the guide into the Accessibility list, then turn on Voxloom.
2. **Microphone.** Choose **Authorize** (授权) on the Microphone card, then click **Allow** in the macOS prompt. Start dictating when the model is ready.

The demo uses excerpts of human speech recordings from Google FLEURS, trimmed and adjusted for volume. [Audio source](https://huggingface.co/datasets/google/fleurs) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)

### Restore access after an update

Voxloom uses ad hoc signing and has no Apple notarization. If Accessibility stops working after an update while the entry still shows as enabled, remove the old entry with **−**. Drag in the Accessibility card from the new guide and turn on Voxloom. The guide’s **Drag not working?** (拖入没反应？) button shows these steps.

## Dictate

| Action | Controls |
| --- | --- |
| Insert directly | Place the cursor at the insertion point. Press **Fn** to start recording. After release, Voxloom captures about 150 ms more audio to retain the end of the utterance. It requests a paste once it verifies that the original field or document canvas is still focused. |
| Edit before inserting | Press **E** while holding **Fn**. Release to open the draft. In the draft window, press **Enter** to insert or **Shift+Enter** for a new line. |
| Cancel the recording | Press **Esc** while holding **Fn**. |

You can also hold the waveform button on the floating bar. If Voxloom cannot verify the target, it keeps the transcript in the draft for editing, copying, or manual insertion. When the draft is collapsed, press **Enter** at the original insertion point if you have not used the keyboard or pointer since dictating. Each recording can last up to 60 seconds. The push-to-talk shortcut is configurable in Settings.

## Models and privacy

- **Transcription** uses local Qwen3-ASR 1.7B (4-bit) with Chinese, English, automatic language detection, and vocabulary hints. Upgrading switches existing Whisper selections to Qwen3-ASR. Separate vocabulary hints with English or Chinese commas, as in `Feishu Docs, Core Audio, Voxloom`.
- Settings also offers Qwen3-ASR 1.7B 8-bit as a 2.47 GB download. Dictation stays available with the ready model. Switching the selection leaves the download running, and the close icon cancels it.
- FireRedASR2-AED is also available as an experimental 4.57 GB download. It detects language automatically and emits unpunctuated text. Vocabulary hints remain available to the optional Omni review. [Mac benchmark](docs/reports/fireredasr2-aed-2026-11-27.md)
- **Audio review** is off by default. Builds that offer Qwen3-Omni can enable it in Settings with a roughly 19.9 GB download. It reviews the audio and draft using up to 300 cleaned words from the target window. Omni uses the GPU by default.

In a historical M2 Pro sample, the app and loaded Qwen ASR used about 1.92 GiB of memory. Omni resource usage still needs a separate measurement.

## Build from source

Requires Apple Silicon, Swift 6, and Python 3. This builds `Voxloom.app`, which downloads models on demand.

```bash
bash scripts/prepare-app.sh --runtime-only
python3 scripts/package-app.py --external-models
```

[Testing and reproduction](docs/testing.md) · [Third-party models and dependencies](docs/third-party.md) · [Development guidelines](AGENTS.md) · [DMG release workflow](.github/workflows/package-dmg.yml)
