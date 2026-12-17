# dictate

Local dictation with a live preview, bound to Super+D (`karabiner/super.conf`). Whisper runs on this Mac and nothing leaves it.

## Setup

```sh
brew install whisper-cpp
mkdir -p ~/.local/share/dictate
curl -L -o ~/.local/share/dictate/ggml-large-v3-turbo.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin
mac/dictate/build        # -> ~/Applications/Dictate.app
```

The first run asks for Microphone and Accessibility permission. Accessibility is needed to press Cmd+V for you. Each rebuild changes the ad-hoc signature, so macOS may ask for Accessibility again: re-tick Dictate in System Settings → Privacy & Security → Accessibility.

Self-test (needs the model): `~/Applications/Dictate.app/Contents/MacOS/Dictate --selftest`

## Use

| key | what it does |
|---|---|
| Super+D | start; while talking: stop and paste; when paused: paste |
| Esc, Esc | discard (the first Esc only warns, for 2 s) |
| Tab | language: auto → EN → UK → RU |
| Cmd+E | stop and open the text in nvim in a small Ghostty window |
| Cmd+R | when paused after editing: keep talking, new speech is added after your text |

Esc, Tab, Cmd+E and Cmd+R are taken over only while the pill is on screen. While nvim is open they're released.

After you quit nvim, the pill comes back paused with whatever you saved. If you quit without saving, the text stays as it was before. Nothing is pasted until you press Super+D.

The last dictated or discarded text is kept in `~/.local/share/dictate/last.txt`.

## How it works

- `open -g Dictate.app` starts the app, or sends the running app a "reopen" event, which acts as the toggle. There is no separate IPC.
- On first use it starts `whisper-server` with `large-v3-turbo` on port 8178. The server is killed after 5 minutes without dictation, freeing about 1.6 GB of RAM. While the model loads, the pill says "loading model · recording". Audio is already being recorded and shows up once the model is ready. Server log: `~/.local/share/dictate/server.log`.
- Live preview: every second, the last 30 s of audio is transcribed again. On stop, one final pass runs over the whole take, so the pasted text can be slightly better than the last preview.
- Text you edited in nvim is never transcribed again. Only audio recorded after the edit is transcribed and added to the end.
