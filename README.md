<h1 align="center">Skyfall for Omarchy</h1>

<p align="center">
  Say what to do, and it is done on your desktop: by a model that runs on this computer.
</p>

<p align="center">
  <img src="docs/images/omarchy-panel.png" alt="The panel in Omarchy's bar asks whether Skyfall may click and type in Chromium, with the buttons Just show me, Allow once, Always allow and Cancel" width="720">
</p>

This is a fork of [Skyfall](https://github.com/PycKamil/skyfall) by PycKamil, a local-first
computer-use agent for macOS. The engine is upstream's: how a request is understood, which step
comes next, and when you are asked first. What is new is all that touches the desktop: Hyprland,
AT-SPI, a panel in Omarchy's bar, and llama.cpp in place of Apple's Core AI. Upstream's own
description is in [README.macos.md](README.macos.md).

> [!WARNING]
> This is alpha software that clicks and types for real. It asks before it works in an app and
> before it sends, deletes or buys. It can still press the wrong thing.

## Install

It needs Omarchy 4 on x86-64 and about 6 GB of free memory while it works.

```sh
omarchy pkg add llama-cpp ggml-vulkan tesseract tesseract-data-eng podman
git clone https://github.com/gatewayweb/skyfall-omarchy && cd skyfall-omarchy
bin/build                                    # in a container; about 2 minutes, more the first time
bin/install --hotkeys --model gemma-4-e2b    # downloads 4.3 GB
```

`bin/uninstall` takes it all back; with `--models` the downloads go, too.

**Voice.** Skyfall uses Omarchy's dictation: whichever backend is chosen with
`omarchy default dictation` — [Voxtype](https://voxtype.io), Hex or Superwhisper — through
`omarchy-dictation`. Install one first (it asks for your password and may download a speech model),
then add the voice key:

```sh
omarchy install dictation voxtype    # or hex, or superwhisper
bin/install --dictation
```

Hold Right Alt while the panel is open, or hold Super+Ctrl+Shift+Y anywhere to open the panel and
speak. Let go, and Skyfall runs what was said once the words have landed in the field. The mic button
in the panel does the same with the mouse. Outside Skyfall, dictation keeps working as Omarchy set it
up: hold Right Alt or press Alt+Space, and the words are typed where you are typing. Nothing is sent
to a server.

**If Voxtype shows a moving waveform but transcribes nothing:** check the microphone is not switched
off first. On a Framework Laptop 13 the physical microphone privacy switch sits to the left of the
webcam; while it is red/disconnected the codec still exposes a noise-only input, so the waveform
moves but Whisper hears no speech. `framework_tool --privacy` (package `framework-system`) reports
Microphone and Camera as Connected or Disconnected. On this Framework 13 the internal-mic route
also clips room tone at 100% (Capture +30 dB plus Internal Mic Boost +30 dB = +60 dB); 35%
(Capture +30 dB, Boost 0) gives clean speech.

On some laptops (the Realtek ALC295 here) the microphone also rails at full scale for about a second
when PipeWire resumes it from idle suspend. Voxtype opens the mic and starts recording at once, so speech in that first second becomes
DC and Whisper judges the take "no speech". Keeping the mic source awake fixes it: a WirePlumber
rule with `session.suspend-timeout-seconds = 0` for the input's `node.name` (find it with
`pactl list short sources`), plus a oneshot user service after `wireplumber.service` that runs a
short `parec` capture once at login so the source settles to idle before the first dictation.
Both live in `~/.config/wireplumber/wireplumber.conf.d/internal-mic-no-suspend.conf` and
`~/.config/systemd/user/internal-mic-warmup.service` on this machine; copies are in
`linux/quirks/realtek-alc295-mic/`.

**Web pages.** Chrome, Chromium and Brave only describe their pages to other programs when they are
started with `--force-renderer-accessibility`. Without it Skyfall sees the browser's own buttons
and has to read the page from a picture. `bin/install --browsers` adds the flag to
`~/.config/*-flags.conf`; start the browser again afterwards. It makes heavy pages somewhat slower,
so it is not done unasked.

## Use

| | |
|---|---|
| Super+Ctrl+Y, or the icon in the bar | opens the panel: type a request, Enter |
| Super+Ctrl+Shift+Y (hold), with dictation | opens the panel and listens; let go and it runs what was said |
| Right Alt (hold), or Alt+Space, with dictation | dictates into the panel's field; the panel sends it when the words are in |
| Shift+Enter | only shows where it is, and presses nothing |
| Super+Ctrl+Alt+Y, or a right click on the icon | stops at once |
| moving the mouse or pressing a key | pauses while it clicks and types; the card has a button to go on |
| Up | earlier requests |

From a terminal: `skyfall ask "open the calculator"`, `skyfall stop`, `skyfall models`.

Some requests that work:

- *go to workspace 3*, *turn the volume down*, *turn on night light*, *click the wifi icon in the bar*
- *open the calculator*, *close this window*, *make this window full screen*
- *open amazon*, *open reddit*, *search amazon for headphones*: a well-known site named without a
  domain opens in the default browser when no installed app has that name
- *install t3 code*, *install chrome*, *install vs code*, *install jq*, *install packages*,
  *install from the AUR*, *install apps*
- *click on contact*, *type Ada Lovelace in the name field, tick the newsletter box and click save draft*
- *set the language to French*, *sort by price*, *scroll to the bottom*
- *what is the total?*, *show me where the help button is*

What is asked of the desktop itself is a fixed list of orders and needs no model. The rest goes
through upstream's cascade: rules first, then the model picks a control from the list the app gives
to screen readers, and a picture is looked at only when that list has no answer.

**Installing software.** *install t3 code*, *install chrome* or *install vs code* runs the same
installer row Omarchy's install menu has, read live from
`/usr/share/omarchy/default/omarchy/omarchy-menu.jsonc` and the user extension
`~/.config/omarchy/extensions/omarchy-menu.jsonc`. *install jq* installs an Arch package: from the
official repositories with `omarchy-pkg-add` when `pacman -Si` finds it, otherwise from the AUR with
`omarchy-pkg-aur-add`. Say *install jq from the AUR* to force the AUR, or *install package jq* to
force a package name. *install packages* opens Omarchy's package picker and *install from the AUR* its
AUR picker; *install apps* opens the install page of the menu. Software that is already installed
answers instead of running, and `reinstall <installer>` reruns a curated installer even when Omarchy
marks it installed. Every real install, curated or package, asks for confirmation first; opening a
menu page or picker does not install anything by itself. A name shared by two installers (*install
claude*) is asked about, and an unknown multi-word name is declined.

## Models

One model plans. It can also point, that is, find something on a picture that the app does not
describe. A second model can do that better.

| | Download | Memory in use | 52 whole tasks | Right spot in 115 pictures | One look |
|---|---|---|---|---|---|
| **gemma-4-e2b**, plans by default | 4.3 GB | 5.7 GB | **49** in 70 s | 15 | 9.5 s |
| gemma-4-e4b | 6.1 GB | not measured | 46 in 117 s | 25 | 11.6 s |
| gui-owl-1.5-4b | 3.3 GB | 6.8 GB | 44 in 147 s | 73 | 7.6 s |
| **holo-3.1-4b**, points best | 3.7 GB | 4.9 GB | 46 in 202 s, one wrong action | **80** | 7.8 s |
| mai-ui-2b, points only | 2.7 GB | 5.5 GB | – | 69 | 5.6 s |
| **holo-3.1-0.8b**, points fastest | 1.3 GB | 1.8 GB | – | 59 | **2.2 s** |

The tasks are upstream's `bench tasks`, on simulated screens. The pictures are 115 of upstream's pointing
benchmark, more than half of them hard ones: small targets, or very large screens. On the 51 ordinary
ones the large Holo finds 47, the small one 39 and gemma-4-e2b 15.

Our advice: `gemma-4-e2b` with `holo-3.1-0.8b`, together about 7.5 GB. With memory to spare and a faster
graphics chip, `holo-3.1-4b`.

```sh
skyfall models get holo-3.1-0.8b
skyfall models use gemma-4-e2b --pointer holo-3.1-0.8b
```

Any other GGUF that llama.cpp runs can be added in `~/.config/skyfall/models.json`. After 15 minutes
without a request the memory is given back (`--idle` changes that).

**Upstream's own model does not run here.** It is a Gemma 4 E2B trained on Skyfall's prompts, and it
is published only in Apple's format. The models above are the ordinary published ones. They pick
something even when nothing fits, and are as sure of it, so this fork has a second look at each pick
that shares no word with the request. [docs/fine-tuning.md](docs/fine-tuning.md) sets out how a tuned
model can be trained for this fork and loaded through llama.cpp.

## What was measured

All on one laptop: Ryzen 5 7640U with its built-in Radeon 760M, 30 GB of memory.

Real tasks on the desktop with `gemma-4-e2b` alone, each checked by what changed (`linux/live-tasks`):

| | First run | Now | Typical time |
|---|---|---|---|
| 25 tasks, used to find and fix mistakes | 8 | 24 | 0.2 s |
| 23 others, written afterwards (`--fresh`) | **17** | 18 | 0.8 s |

17 of 23 is the honest number: the first list was tuned on. Nothing wrong was clicked in that run. Of the
six that failed, five stopped or asked, and one scrolled only part of the way. A *Now* that is still not
right: "look for books by Tolstoy", "order the books by title", and things only seen on a picture. With
`holo-3.1-0.8b` it finds all three of those, and asks before it clicks two of them.

**Built and used on a real Omarchy desktop:** the requests above, the panel with each of its cards,
the hotkeys, asking and refusing, pause and go on, undo, a coding agent over MCP, a second (virtual)
monitor at another scale, installing and uninstalling.

**Dictation, tested end to end with synthesized speech through a virtual microphone:** Voxtype on
the GPU (base.en, about 0.15 s a sentence), words typed into the panel, sent when they settle,
cancelled dictation left unsent, text typed before speaking kept, and the helper behind
Super+Ctrl+Shift+Y. The physical microphone and the Super+Ctrl+Shift+Y chord itself were not pressed
by hand: the key was checked in Hyprland's registered binds, and the helper it runs was tested
directly. Hex and Superwhisper were exercised with stand-in programs answering like their documented
status and stop commands, through Omarchy's own adapters, but not with those apps installed.

**Installs, tested in simulation and in previews only:** the menu catalog parser, name matching,
link validation and request resolution are covered by unit tests, and `skyfall act` previews resolve
the install examples above to the expected Omarchy actions. A live curated install, a live package
install and driving Omarchy's fzf pickers from Skyfall were not run. The T3 Code installer was
deliberately not run: `omarchy-install-ai-t3-code` downloads the AppImage, themes it and replaces or
migrates the existing npm install on this machine.

**Only tested in simulation:** the 974 automatic tests, upstream's and new ones, and the 52 whole
tasks above.

**Never run:** a real microphone, a second physical monitor, other distributions, and graphics other
than AMD's.

## What keeps you in charge

- It asks for each app: only show me, once, or always. Only the panel in Omarchy's bar can answer:
  another program that speaks to Skyfall's socket is refused.
- Sending, deleting and buying are always confirmed, also in the apps you allowed. So is installing
  a package or running an Omarchy installer. So is a place that was found by eye with a model not
  trained for it: the pointer is put there, and you say yes or no.
- It never clicks or types in a password manager or a password field, and refuses `rm -rf`, `sudo`
  and downloads piped into a shell. Other commands in a terminal are confirmed.
- Its own card is never in the pictures it looks at.
- Nothing leaves the computer. The models answer on a private socket, not on a network port, and the
  only download is the one you ask for. What it did is kept in `~/.local/share/Skyfall/action-log.jsonl`
  and nowhere else.

This guards against mistakes. It is no sandbox: a program that runs as you can do all this without Skyfall.

## Coding agents

Off until you allow it in the panel's settings. Then, for Claude Code:

```sh
claude mcp add --scope user skyfall -- ~/.local/bin/skyfall mcp
```

The agent gets `look`, `click`, `type`, `press`, `scroll`, `drag`, `open` and `stop`. You allow each
app, and each risky step waits for your click. The local model also reads every step the rules find
harmless, and can have you asked. In a test with 40 steps it was not tuned on, it asked about all 20
risky ones and about 5 of the 20 harmless ones. Terminals are off limits to agents. What an agent reads on your screen goes
wherever that agent sends it.

## Known limits

- An app that describes nothing to screen readers can only be worked by eye. Terminals are such apps.
- Read without trouble: apps made with GTK 3, GTK 4 and Qt, LibreOffice, Chromium, and VS Code started
  with the same flag as the browsers. Other Electron apps need that flag, too.
- Languages other than English work as upstream wrote them, but were not tried on Linux.
- grim 1.5 crashes now and then when it takes a picture of one window. Skyfall then takes one of the area.

## How it is built

Upstream's Swift files are nearly unchanged, so its new versions can be merged. Where they expect
Apple's frameworks, `swift/Sources/Linux/` has modules of the same names with what is needed of them,
and folders called `Linux` hold what is done differently.

| | |
|---|---|
| `swift/Sources/Linux/` | Hyprland, AT-SPI, virtual keyboard and pointer, pictures |
| `swift/Sources/SkyfallCore/Linux/` | the models, reading text from pictures, rules for the published models |
| `swift/Sources/SkyfallSession/Linux/` | the background program and its socket |
| `linux/shell-plugin/` | the panel in the bar |
| `linux/live-tasks` | 48 real tasks on the desktop, each checked by what changed |

`bin/test` runs all tests in a container. `linux/live-tasks` runs on your desktop, in windows of its
own. `bin/bench` runs upstream's benchmarks with any of the models.

## License

As upstream: [LICENSE](LICENSE). The models have licenses of their own; `skyfall models list --json` names them.
