# Avion

A lightweight, personal macOS desktop agent I built for fun — basically a tiny floating command bar (`⌥ Space`) that can see your screen, click and type for you, run instant Mac shortcuts, and talk back in a natural voice.

![Avion floating command bar with Liquid Glass](assets/avion-pill.png)

## Why I built this

When I first heard about OpenAI's **Skydive**, I really wanted to try having an AI agent actually drive my Mac. The catch: I didn't have a paid ChatGPT plan. So instead of waiting around or paying for a subscription, I figured I'd build a scrappy version myself using the new **NVIDIA NOCA** and free-tier AI models (Google AI Studio / Gemini Flash Lite and NVIDIA Nemotron).

Hence **Avion** — just a fun side project to see how far I could push a local-first macOS agent on my MacBook Air without spending money on a plan.

## Download & Install

Grab **`Avion-Installer.dmg`** directly from the **[`dist/` installer folder in this repo](dist/)**.

### Requirements
- Apple Silicon Mac (macOS 14+, tested on macOS 27 / M5)
- **Homebrew** installed (`brew.sh`)
- Free API keys from:
  - **Google AI Studio** (`aistudio.google.com`) — Gemini, used for vision, fast action loops, and primary TTS
  - **NVIDIA Build** (`build.nvidia.com`) — Nemotron, used for NOCA's general/planning routes

### Steps
1. Open **`Avion-Installer.dmg`** and drag **Avion.app** into **Applications**.
2. Launch **Avion** from Applications.
   - *Gatekeeper note:* Because this isn't notarized with a paid Apple Developer account, macOS might block it on first open. Run this once in Terminal and open it again:
     ```zsh
     xattr -cr /Applications/Avion.app
     ```
3. On first launch, the **Setup Wizard** will pop up automatically:
   - Paste your **Google AI Studio (Gemini)** and **NVIDIA** API keys. They're stored straight in your **macOS Keychain** (never written to plaintext files).
   - Keep **Install NOCA sandbox** and **Install offline voice (Kokoro-82M)** checked if you want the full setup, then hit **Install & Continue**.
   - The wizard automatically downloads/installs whatever is missing (Python 3.12, backend venv, Colima, Docker CLI, NOCA CLI, Kokoro-82M voice models, `~/.noca/router.yaml`, etc.) and skips anything you already have.
4. Grant the requested macOS permissions when prompted: **Screen Recording**, **Accessibility**, **Microphone**, and **Speech Recognition**.
5. Click **Launch Avion** — press **`⌥ Space`** anywhere to summon it!

### Build the `.dmg` from source
If you'd rather build it yourself:

```zsh
cd avion
zsh macos/build-dmg.zsh
```

The built disk image lands at `dist/Avion-Installer.dmg`.

## Quick things you can do

- **Press `⌥ Space`** to show/hide the floating pill (drag the `≡` handle anywhere; toggle **Liquid Glass** on/off from the menu bar or expanded panel).
- **Instant shortcuts (`<100ms`, zero API calls):**
  - `open Safari`, `open youtube.com`, `in safari, open new tab and goto youtube.com`
  - `google Swift concurrency`, `youtube lo-fi beats`
  - `battery`, `free disk`, `what time is it`, `mute`, `unmute`, `volume 40`, `dark mode`, `quit Notes`
- **Visual desktop tasks:** Just type what you want done on screen and hit Return. Avion hands focus back to the app you were using, takes screenshots, and chains clicks/typing/hotkeys.
- **Routines:**
  - `save routine morning: open Safari; open Notes`
  - `update routine morning: open Safari; open Slack; open Mail`
  - `list routines` / `delete routine morning`
  - Just type `morning` to run it.
- **Hands-free voice:** Click the mic icon to talk; it auto-sends after a short pause and reads replies back naturally (pausing the mic while speaking so it doesn't hear itself).
- **NOCA sandbox mode:** Prefix a prompt with `noca:`, `sandbox:`, or `chrome:` (or click **Terminal/Browser** inside the expanded bar) to route heavier multi-step tasks through the NOCA sandbox.
- **Emergency stop:** Double-tap `Esc` anywhere (or hit the red stop button).

## How it's put together (Architecture)

Everything runs locally on the Mac, with only the model inference hitting free API endpoints:

```mermaid
flowchart TB
    subgraph Mac["macOS App (Avion.app — SwiftUI)"]
        UI["Floating Pill UI + Menu Bar + Setup Wizard"]
        Cap["ScreenCaptureKit (excludes Avion)"]
        Act["CGEvent ActionExecutor (clicks, typing, hotkeys)"]
        Audio["Apple Speech (on-device STT) + AVAudioPlayer"]
    end

    subgraph Bridge["Local FastAPI Bridge (127.0.0.1:8765)"]
        Route["/route (shortcuts, routines, routing)"]
        Vision["/vision/* (grounding & batched steps)"]
        TTS["/tts (hybrid voice)"]
        DB[("SQLite (avion.db)")]
    end

    subgraph Voice["Voice Engines"]
        GemTTS["Gemini 3.8 Flash-Lite TTS (primary)"]
        Kokoro["Kokoro-82M ONNX (offline fallback)"]
    end

    subgraph Noca["NOCA Sandbox Stack (Colima + OpenShell + Docker CLI)"]
        Router["NOCA Router (127.0.0.1:8090)"]
        Nemotron["NVIDIA Nemotron (general / planning)"]
        GemVis["Gemini Flash Lite (vision)"]
    end

    UI --> Route
    Cap --> Vision
    Vision --> Act
    Audio <--> TTS
    Route --> DB
    TTS --> GemTTS
    TTS -. fallback .-> Kokoro
    Route --> Router
    Vision --> Router
    Router --> Nemotron
    Router --> GemVis
```

- **Why Colima instead of Docker Desktop?** Lighter footprint on Apple Silicon and no heavy GUI sitting in the background.
- **Why hybrid models?** Nemotron handles NOCA's multi-turn harness nicely, while Gemini Flash Lite is super fast for single-turn screenshot grounding and batched UI actions.
- **Why hybrid TTS?** Apple's built-in voices sounded a bit robotic to me, so Gemini TTS handles natural speech first, and a warm local **Kokoro-82M** ONNX worker steps in automatically if Gemini is slow or you're offline.

## Things I learned along the way

Building an app like this was completely new to me — before Avion, I'd never touched macOS desktop automation, sandboxes, or native packaging. A few cool things I got introduced to while putting it together:

- **NVIDIA NOCA & OpenShell:** Getting to play with NOCA's local router, sandboxed controllers (Computer, Browser, Terminal), and model routing config (`router.yaml`).
- **Colima + Docker CLI on Apple Silicon:** Running a lightweight Linux VM for containers without Docker Desktop.
- **macOS internals:** `ScreenCaptureKit` for grabbing frames without capturing my own overlay, `CGEvent` for sending clicks/hotkeys (and why yielding keyboard focus matters so you don't accidentally type into your own search bar!), and global hotkeys with Carbon (`⌥ Space`).
- **Permissions & signing:** How macOS TCC permissions (`Accessibility`, `Screen Recording`) get tied to code-signing identity — creating a local persistent signing cert saved me from re-granting permissions after every rebuild.
- **Voice & latency tricks:** First-sentence parallel TTS pipelining, HTTP keep-alive connections, and keeping a local Kokoro-82M worker warm via a separate Python 3.12 venv (since `onnxruntime` didn't have Python 3.15 wheels yet).
- **Shipping a macOS app:** Bundling a Python backend inside `.app/Contents/Resources/`, storing user secrets in Keychain, building a first-run SwiftUI setup wizard, and packaging everything into a `.dmg`.

## License

MIT — see [LICENSE](LICENSE).
