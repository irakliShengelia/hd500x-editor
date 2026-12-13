# Development

```bash
swift build                 # the kit, the app, the probe and the MCP relay
swift test                  # no pedal needed
./scripts/make-app.sh       # build/HD500X Editor.app, ad-hoc signed
./scripts/package.sh        # dist/HD500X-Editor-<version>.zip (see the README for signing)
swift scripts/make-icon.swift   # redraws Resources/AppIcon.icns
```

Releases: set the version in `VERSION`, note the changes in `CHANGELOG.md`, then push a tag
(`git tag v0.2.0 && git push origin v0.2.0`). The Release workflow tests, packages and publishes
it, signed and notarized if the repository has the secrets listed in the README.

## The command-line probe

`hd500x-probe` checks the protocol against a real pedal. Quit the app first: only one program can
own the pedal's editor interface.

```bash
swift build
swift test
.build/debug/hd500x-probe list           # is the pedal there, and is interface 1 free?
.build/debug/hd500x-probe info           # current setlist/preset + global settings
.build/debug/hd500x-probe setlists       # the 8 setlist names and their 16 stored bytes
.build/debug/hd500x-probe name-setlist 8 "Sunday Gig"   # rename a setlist, read it back
.build/debug/hd500x-probe tempo          # the sound's tempo; `tempo 96.5` sets it and reads it back
.build/debug/hd500x-probe dump           # decode the sound loaded now, save the raw 4096-byte body
.build/debug/hd500x-probe dump 1:12B     # a stored preset (setlist 1-8, preset 1A-16D or 0-63)
.build/debug/hd500x-probe listen 30      # print what the pedal reports while you turn knobs
.build/debug/hd500x-probe backup backups/mine   # all 512 presets + edit buffer + index.json
.build/debug/hd500x-probe restore backups/mine --setlists 8   # put setlist 8 back (the pedal's copy is saved first)
HD500X_TRACE=1 .build/debug/hd500x-probe listen 60 2> trace.log   # capture raw traffic…
.build/debug/hd500x-probe decode trace.log      # …and replay it offline through the decoder
.build/debug/hd500x-probe show backups/mine/s1-1A.bin   # decode saved presets without the pedal
.build/debug/hd500x-probe models --all          # every model name and its parameters
HD500X_TRACE=1 .build/debug/hd500x-probe info   # hex of every USB message
```

These change what the pedal plays, but not its memory:

```bash
.build/debug/hd500x-probe set ampA DRIVE 63%    # a knob, by name or id (0x3F100003)
.build/debug/hd500x-probe switch fx1 on         # a block on or off
.build/debug/hd500x-probe model cabB 0x01070003       # a block's model, by name or id (knobs go to defaults)
.build/debug/hd500x-probe select 1:5D           # switch presets (discards unsaved edits)
.build/debug/hd500x-probe load saved.bin        # play a saved body without storing it
```

This one writes the pedal's memory:

```bash
.build/debug/hd500x-probe store saved.bin 8:16D [--name "New name"] [--keep DIR]
```

`store` saves the slot's current contents to `DIR` (default `./replaced`) first, then reads the
slot back and compares every byte. To undo it, `store` the saved file back.

Quit POD HD500X Edit before running the probe. Only one program can own the interface.


## Layout

| Path | What |
|---|---|
| `Sources/HD500XKit/Message.swift` | Message header, command bytes, 60-byte packet framing, reassembly |
| `Sources/HD500XKit/Preset.swift` | 4096-byte preset body: name, tempo, 12 blocks × 12 parameters, locations |
| `Sources/HD500XKit/USBTransport.swift` | IOUSBHost transport: find, configure, open interface 1, request/reply, push events |
| `Sources/HD500XKit/POD.swift` | High-level API: read edit buffer / slots / globals, decoded pedal events |
| `Sources/HD500XKit/Backup.swift` | Backups (all setlists or some): every preset as a raw body, plus `index.json`, one preset per step |
| `Sources/HD500XKit/Restore.swift` | Reading a backup folder back, and restoring it: save first, write what differs, verify, rename setlists |
| `Sources/HD500XKit/Bank.swift` | Banks of four presets (A–D), and bank up and down |
| `Sources/HD500XKit/Tempo.swift` | Tempo range and text, and working out a tempo from taps |
| `Sources/HD500XKit/SetlistName.swift` | Setlist names as the pedal stores them (16 bytes, space-padded) |
| `Sources/HD500XKit/PresetSearch.swift` | Finding presets by name or place, and the preset names remembered between launches |
| `Sources/HD500XKit/UndoHistory.swift` | Undo steps: what each edit replaced, merging one knob's moves, grouping an agent's tool call |
| `Sources/HD500XKit/Writing.swift` | Knobs, on/off, models, preset switching, edit-buffer writes, verified slot stores |
| `Sources/HD500XKit/ModelCatalog.swift` | Names: FX categories and amp knobs built in, the rest from POD HD500X Edit |
| `Sources/HD500XKit/LineSixEditorReader.swift` | Reads model and parameter names, and which picture each model has, from an installed POD HD500X Edit |
| `Sources/HD500XKit/Units.swift` | Real units: knob ranges and menus by Line 6 type code, tempo-sync notes |
| `Sources/HD500XKit/CabSettings.swift` | Cab mic and tone settings: where they're stored, mirroring pushes, sending changes |
| `Sources/HD500XKit/LineSixPictures.swift` | Reads the editor's picture bundle (`App.imb`) when a picture is shown |
| `Sources/hd500x-probe/main.swift` | CLI used to validate against hardware |
| `Sources/HD500XAgent/MCPServer.swift` | MCP over JSON-RPC 2.0, one message per line |
| `Sources/HD500XAgent/ToneTools.swift` | The tools agents see: schemas, instructions, argument checks, tone descriptions |
| `Sources/HD500XAgent/LocalSocket.swift` | The app's Unix socket and its client |
| `Sources/hd500x-mcp/main.swift` | Relay an MCP client starts: stdio ↔ the app's socket; starts the app if needed |
| `Sources/HD500XEditor/PedalStore.swift` | App state: connection, live mirror of the edit buffer, editing, saving, preset cache, backups, agent operations |
| `Sources/HD500XEditor/Undo.swift` | Undo and redo: puts a step's values back on the pedal through the same calls the edits used |
| `Sources/HD500XEditor/PedalAgent.swift` | Runs the tools against the app's state; starts and stops the agent socket |
| `Sources/HD500XEditor/*View*.swift`, `ModelPicker.swift`, `AgentSetupSheet.swift` | SwiftUI: sidebar, signal chain, block cards, inspector, searchable model picker, save sheet, status bar, AI Agents sheet |
| `Sources/HD500XEditor/ParameterControls.swift`, `ModelPicture.swift` | Knob rows (fine values, EXP assignment, heel/toe, whole-number steppers) and model pictures |
| `scripts/make-app.sh` | Builds and ad-hoc signs `build/HD500X Editor.app` |
| `scripts/make-icon.swift`, `Resources/AppIcon.icns` | Draws the app icon (original artwork: a lit footswitch under a scope trace) at every size and writes the `.icns`; run `swift scripts/make-icon.swift` to redraw it |
| `Tests/HD500XKitTests` | Framing, encoding, decoding, undo history, preset search, setlist names, banks, tap tempo, restoring backups, MCP and socket tests (no hardware needed) |

| `scripts/package.sh` | Builds the release zip in `dist/`, signed with Developer ID and notarized when configured |
| `.github/workflows` | CI (build and test on every push) and Release (package and publish on a `v*` tag) |

## Roadmap

1. ~~**Hardware check**~~: `list`, `info`, `dump`, `backup` and `listen` are all confirmed on an HD500X.
2. ~~**Model catalog**~~: model and parameter names, read from POD HD500X Edit, and each
   parameter's real units or choices.
3. ~~**Safe writes**~~: edit buffer and slots, with the replaced preset kept and a byte-for-byte
   read-back, renaming setlists (`0x2A`), and restoring a whole backup (only what differs, with
   the pedal's previous presets saved first).
4. ~~**Live editing**~~: knobs, on/off, models, names and preset switching, kept in sync with the
   pedal, with fine values, expression heel/toe and EXP 1/2 assignment (`0x2E`/`0x2F`/`0x30`).
   Cab mics and settings too (`0x16`), TEMPO SYNC notes (`0x14`/`0x31`) and footswitches (`0x32`).
   Still to do: controller 3's meaning, adding or moving blocks, and the mixer and other preset
   settings (`0x16`).
5. ~~**SwiftUI app**~~: signal chain, preset browser, inspector, editing, save/revert, backups,
   undo/redo across the window, the pedal and AI agents, a searchable model picker and keyboard
   control of blocks, and preset search across setlists. Still to do: drag-and-drop of blocks
   (waits on moving blocks above).
6. ~~**AI agents**~~: an MCP server in the app, with a relay for Claude Code, Claude Desktop and
   other MCP clients. Still to do: emptying and moving blocks, and the settings above.
7. `.5xe`/`.5xs`/`.5xb` import and export, compatible with files from POD HD500X Edit.
