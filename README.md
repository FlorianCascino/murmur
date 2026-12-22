# Murmur

A menu bar app for the Mac that records meetings, transcribes them on-device, and writes
notes with **your own llama.cpp models**.

- **Menu bar first:** a panel with one record button, a live level meter and the last live
  lines. The speech model loads when you press Record and is released afterwards. The
  library window (folders, sorting, search) opens from the panel.

- **Recording modes** (chosen in the menu bar panel before you record):
  - **Call:** your microphone ("You") plus the Mac's system audio (the other side of a
    Teams/Zoom call, split by voice), captured with a Core Audio process tap.
  - **In the room:** several people share the Mac's microphone; their voices are told
    apart (Speaker 1, Speaker 2…). No call audio is recorded.
- **Live preview:** words appear a few seconds after they're spoken (Parakeet v3 via
  [FluidAudio](https://github.com/FluidInference/FluidAudio), on the Neural Engine).
- **Final transcript:** after you stop, each track is transcribed again in full and the
  call audio is split by voice (Speaker 1, Speaker 2…). Rename speakers by clicking them:
  the name also appears in the summary, and stays when a pass is run again. A stray last word
  of a sentence is put back with the speaker of that sentence.
- **Summaries:** sent to a llama.cpp server on this Mac through its OpenAI-compatible API.
  Pick any model the server lists, edit the templates, regenerate with a different one.
  Long recordings are summarized in parts first. `<think>` reasoning is stripped.
- **Accurate pass (optional, per recording):** after the meeting the whole audio goes to an
  audio model on your llama.cpp server (e.g. NVIDIA Nemotron 3.5 Transcribe) via
  `/v1/audio/transcriptions`, asking for a speaker-labelled transcript. Both versions are
  kept: switch with the First version / Accurate pass tabs; summaries use the one shown. Your own voice is
  recognised from the microphone track and labelled "You".
- **Accurate pass queue:** add recordings (right-click, or under Processing) and press Start
  when you don't need your Mac. They run one by one and the Mac stays awake (keep the lid open).
- **Speaker separation:** Standard (pyannote) or Nemotron 3 Diarization, per recording.
- **Folders:** drag recordings onto folders; sort by date, title or length.
- **Upload audio:** in the library (toolbar, ⌘U, or drop files on the window) or from the
  menu bar panel. Choose title, folder, speaker separation, accurate pass and template;
  Murmur transcribes and summarizes the file like a recording. Video files are reduced to
  their sound track first.
- **Export:** Markdown (summary, transcript or both) or copy to clipboard.

Data lives in `~/Library/Application Support/Murmur/`.

## Build

Needs an Apple Silicon Mac on macOS 14.2+ and Xcode (or the Xcode command line tools with Swift 6).

```bash
./build-app.sh          # builds dist/Murmur.app (ad-hoc signed)
open dist/Murmur.app
```

## Connect your llama.cpp

1. Start the server, either from Murmur (Settings › Summary model › **Start llama.cpp service**,
   which runs `~/.llama-app/llama service start`) or yourself, e.g. `llama service start` or
   `llama-server -m model.gguf --port 8080`.
2. Put its address in **Server address** (default `http://127.0.0.1:8080`) and press **Connect**.
3. Choose a model. In router/service mode the server lists every GGUF in your Hugging Face
   cache and loads the one you pick on demand.

Set **Transcript per request** below your model's context size (about 4 characters per token).

## Updating

Each build on `main` is published as a release with `Murmur-build-N.zip`. Put that zip in the updates folder (default `~/Office projects/2612 Transcriber/Updates`, changeable under Settings → Updates). Murmur notices it within a few minutes, or when you open the menu bar panel, and shows **Install build N**. Installing quits Murmur, replaces the app at the install location (default `/Applications/Murmur.app`), deletes the zip and any older copies (`Murmur.app`, `Murmur versie N` folders next to the updates folder), and opens the new build. Recordings and settings are not touched.
