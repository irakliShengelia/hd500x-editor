# HD500X Editor

A native Mac editor for the Line 6 POD HD500X guitar multi-effects pedal, for Apple Silicon Macs on
current macOS. It talks to the pedal over USB directly, with no Line 6 driver, and shows the sound
playing as a signal chain that follows the pedal live: turn a knob on the pedal and it moves in
the window, and the other way round.

> [!IMPORTANT]
> **Not affiliated with Line 6.** HD500X Editor is an independent project. It isn't made,
> endorsed or supported by Line 6 or Yamaha Guitar Group. Line 6, POD and POD HD500X are their
> owners' trademarks, used here only to say which hardware the app works with. No Line 6
> software, firmware, presets, model names or pictures are included: if POD HD500X Edit is
> installed, the app reads names and pictures from your own copy at run time.

> [!WARNING]
> **It writes to your pedal.** Every preset it stores is read back to check it, and what it
> replaces is kept, but back up your presets before you start (**Pedal › Back Up All Presets**).
> Use it at your own risk.

The code is open source under the GNU General Public License v3 (see [License](#license)), so you
can build the app yourself (see [Building from source](#building-from-source)). Ready-made signed
builds are coming to [thinkscale.dev/HD500X](https://thinkscale.dev/HD500X/), and buying one
supports the project. The sections from *What it does* to *AI agents* double as the user guide.

## What it does

- Shows the sound playing as a signal chain with every block's model, switch and knobs, in real
  units (ms, Hz, dB, notes), kept in sync with the pedal both ways.
- Edits everything the pedal's knobs do, plus cab mics and settings, expression pedal heel and
  toe, footswitch assignments, TEMPO SYNC and tap tempo. Undo and redo cover the window, the
  pedal and AI agents alike.
- Browses and searches all 8 setlists × 64 presets without changing what's playing; saves,
  renames, copies and pastes presets, and renames setlists.
- Plays the pedalboard from the window: FS1–FS8, A–D, bank up and down, TAP and the toe switch.
- Backs up all 512 presets in about 30 s and restores a backup, writing only what differs.
- Lets AI assistants such as Claude build and adjust tones through the app over MCP.

## Requirements

- A Mac with Apple Silicon and macOS 14 Sonoma or later (developed and tested on macOS 26).
- A POD HD500X connected over USB. Other POD HD models aren't supported yet.
- Recommended: Line 6's free **POD HD500X Edit** installed in `/Applications/Line6`, for model
  names and pictures. It doesn't need to run, and it isn't changed. Without it, blocks show their
  category and model number, and amps their knob names.

No driver is needed: the pedal's editor connection is a plain USB interface that apps can open
directly (see [docs/PROTOCOL.md](docs/PROTOCOL.md#why-no-line-6-driver-is-needed)). USB audio
isn't supported; use the pedal's outputs.

## Install

1. Unzip `HD500X-Editor-<version>.zip` and move **HD500X Editor** to Applications.
2. Open it. A notarized build opens straight away. A build that isn't notarized makes macOS say
   it can't check the app for malicious software: click **Done**, then open **System Settings ›
   Privacy & Security** and click **Open Anyway** next to HD500X Editor.
3. Connect and switch on the pedal. Quit POD HD500X Edit first: only one program can own the
   pedal's editor connection at a time.

## Using the app

- **Now Playing** is the pedal's edit buffer, kept in sync as you turn knobs, press footswitches or
  change models on the pedal. The block you touch lights up and opens in the inspector.
- **Editing** works on Now Playing, like using the pedal's own knobs. Drag a knob's slider,
  flip a block's switch, click the model name to pick another, or rename the preset with the
  pencil. Right-click a block card to turn it on or off, change its model or set its footswitch.
- **Model picker:** click the model name next to the block name (or **Block › Change Model…**,
  ⇧⌘M) and type to narrow the list by model or category ("echo", "spring", "fuzz"). Arrow keys
  move, Return picks, Esc closes. The current model is ticked; picking it again does nothing.
- **Undo and redo** (⌘Z and ⇧⌘Z, or the arrows next to Revert) cover everything that changes the
  sound playing now: knobs, heel and toe, pedal assignments, on/off, footswitches, cab settings,
  models, names, Revert and Open Preset File. A knob dragged (or nudged with − and +) in one go is
  one step. Knobs turned and switches pressed on the pedal itself are steps too, and each AI agent
  tool call is one step ("AI Change"), shared with the agent's own `undo` tool. The Edit menu names
  the step ("Undo DRIVE"). The history starts when a preset is loaded: switching presets on the
  pedal or in the app clears it. **Revert** then ⌘Z is a quick compare: saved sound, then yours.
- **Keyboard:** **Block › Previous Block** (⌥⌘←) and **Next Block** (⌥⌘→) walk the signal chain,
  **Turn On/Off** (⌘B) switches the selected block, ⌘[ and ⌘] step through presets, ⌥⌘↓ and
  ⌥⌘↑ then ⌘5–⌘8 choose a bank and preset A–D, as on the pedal, and ⌘T is the TAP switch.
- **Real units:** knobs read as Line 6's editor shows them: delay times in ms, rates in Hz, EQ and
  gate levels in dB, pan as L/R, pitch in semitones, everything else in % (to 0.1%). Settings with
  a few choices (LFO shape, on/off switches, pattern steps, KEY, SCALE, SHIFT…) are menus. A delay
  TIME or modulation SPEED shows the note it follows when TEMPO SYNC is on; pick the note (or Off)
  from the block's TEMPO SYNC menu.
- **Footswitches:** the FS menu at the top right of a block picks the footswitch that turns it on
  and off (FS1–FS8 or the EXP toe switch).
- **Pedalboard:** under the signal chain, the pedal's switches sit as on the pedal: FS1–FS4 and TAP
  on top; BANK ▼, A–D (FS5–FS8) and BANK ▲ below; the expression pedal's toe switch beside them.
  - **FS1–FS4** (and the toe switch) show the blocks on them and light in their colour while
    they're on. Clicking one presses it: every block on it changes state, as on the pedal, so a wah
    and a volume pedal on the toe switch swap. A press is one undo step ("Undo FS3"), doesn't count
    as an edit, and presses made on the pedal show here too.
  - **A–D** show the four presets of the bank playing, the one playing lit green. Click one to play
    it (the app asks first if unsaved edits would be lost).
  - **BANK ▼ / ▲** work as on the pedal: they pick the bank below or above (wrapping within the
    setlist) and wait. The bank number blinks and A–D, dashed, show that bank's presets, but
    nothing plays until you choose A–D. Stepping back to the bank playing, or clicking the bank
    number, cancels.
  - **TAP** sets the tempo the way the pedal's TAP switch does: tap it (or ⌘T, **Pedal › Tap
    Tempo**) in time, and from the second tap the tempo follows (the average of the last four gaps;
    a pause of more than 2.5 s starts again). Its light flashes on the beat and it shows the BPM.
    Right-click it, or **Pedal › Set Tempo…**, to type one (30–240 BPM). The tempo is part of the
    sound, as on the pedal: delays and modulations with TEMPO SYNC follow it, the preset shows as
    edited, Save keeps it, and a run of taps is one undo step ("Undo Tempo").
  - **FS5–8** (bottom right) chooses what the bottom row does here: **A–D** (presets, as in the
    pedal's preset mode) or **FX** (FS5–FS8 switch blocks like FS1–FS4, and ▼/▲ step to the
    previous or next preset). It doesn't change the pedal's own setting.
  - **Pedal › Footswitches** has every switch: ⌘1–⌘8 are FS1–FS8 (so ⌘5–⌘8 are A–D in preset
    mode) and ⌘9 the toe switch. **Pedal › Bank Down** (⌥⌘↓) and **Bank Up** (⌥⌘↑) are the bank
    switches. **View › Show Footswitches** hides the panel.
- **Fine control:** click a value to type an exact one in its unit, or use − and + (1% of the
  knob's travel a step, 0.1% with Option held; hold to repeat). The **EXP** badge next to a knob's
  name makes it follow expression pedal 1 or 2 (or none); a knob that follows a pedal gets **Heel**
  and **Toe** rows for where it sits with the pedal back and forward. Right-click a knob for
  **Revert This Knob** (back to the saved value, pedal and heel/toe) or **Copy Value**.
- **Cabs** show their mic (with a picture) and E.R., LOW CUT, RES LEVEL, THUMP and DECAY, with the
  same fine controls; the cab card shows the mic too. A new cab model brings its own defaults.
- **Edited** appears when the sound has changes its slot doesn't have. Footswitch states and pedal
  positions don't count. **Save** (⌘S) stores it in its slot, like SAVE on the pedal.
  **Save to Another Slot…** (⇧⌘S) stores it elsewhere, and the pedal then plays that new copy (as
  the pedal's own SAVE does), so the next ⌘S goes there and not over the original. **Revert** puts
  the saved version back (⌘Z brings your changes back again).
  Every save first copies the preset it replaces to `~/Documents/HD500X Editor/Replaced`, then
  reads the slot back to check it. **File › Open Preset File…** (⌘O) plays one of those copies (or
  a backup, or a `hd500x-probe dump`) on the pedal in place of the sound playing now, so you can
  listen and then save it back; **Show Replaced Presets** and **Show Backups** open the folders.
- **Setlists** read their 64 preset names when you expand them (about 4 s each). Selecting one
  shows that stored preset; the pedal keeps playing what it was playing. **Play on Pedal**, a
  double-click, or right-click › Play on Pedal switches the pedal to it.
- **Rename Setlist…** (right-click a setlist, or **Pedal › Rename Setlist…** for the setlist of the
  preset shown) names it, up to 16 characters. Setlist names aren't part of any preset, so the
  pedal keeps the new name at once, with nothing to save; the app reads it back to check, and the
  status bar says what it was before. ⌘Z doesn't take it back: rename it again.
- **Find Presets** (the field at the top of the sidebar, ⌘F) finds presets by name in all eight
  setlists, ignoring case and accents, every word in any order ("clean trem"); a place works too
  ("3D", "1:3D"). ↑ and ↓ step through the results, showing each; Return plays the one shown;
  Esc clears. Names seen before are kept in `~/Library/Application Support/HD500X Editor/preset-names.json`,
  so results appear at once (dimmed until checked) while the pedal is read again in the background
  (about 30 s for all 512, one preset at a time, so editing carries on). Right-click a result for
  **Show in Setlist**. **Previous Preset** (⌘[) and **Next Preset** (⌘]) step through the setlist
  like the pedal's bank switches. If the sound playing now has unsaved edits, or its saved copy
  couldn't be read to tell, the app asks first.
- **Back Up** (⇧⌘B) saves all 512 presets, the edit buffer and an `index.json` to
  `~/Documents/HD500X Editor/Backups/<date>` in about 30 s. You can keep editing while it runs:
  it reads one preset at a time, so knob turns get through in between.
- **Pedal › Restore Backup** lists the backups in that folder, newest first (backups the app took
  before a restore say so), with **Choose Folder…** for any other. A sheet shows the backup's
  setlists, ticked, with any name that differs from the pedal's ("now “User 3”"); untick the
  ones to leave alone. Restoring then:
  1. saves the pedal's presets in those setlists, and their names, to
     `Backups/<date> before restore` (so a restore is undone by restoring that);
  2. only once that is complete, writes just the presets that differ, reading each back to check
     it byte for byte;
  3. renames setlists whose names differ;
  4. if the preset playing was rewritten, switches to it again so the pedal plays what was
     restored (the sheet warns when that would lose unsaved changes).

  It takes about 4 s a setlist (30 s for all 512) plus a moment per changed preset, with progress
  in the toolbar; editing waits until it's done. The editor's undo doesn't cover it.
- **Copy and paste presets:** select a preset in the list (or Now Playing) and choose **Edit ›
  Copy Preset** (⌥⌘C, or ⌘C while the list has the focus, or right-click › Copy). Select where it
  goes and choose **Paste Preset** (⌥⌘V, ⌘V, or right-click):
  - onto a stored preset, it's stored there, read back to check it, and the preset it replaces is
    kept in `Documents/HD500X Editor/Replaced`. Pasted onto the preset playing, the pedal plays
    the pasted sound too;
  - onto **Now Playing**, it replaces the sound playing now without storing anything (save to keep
    it).

  A paste is one undo step ("Undo Paste “Clean Chorus”"), whichever preset is shown. A saved
  `.bin` preset copied in Finder pastes too.
- The app reconnects by itself when the pedal is plugged in, switched on, or released by another
  program. Only one program can own the pedal's editor interface, so quit `hd500x-probe` and
  POD HD500X Edit while the app runs.

## AI agents (MCP)

The app is also an MCP (Model Context Protocol) server, so you can ask an AI assistant for a sound
("a clean tone with a slow chorus and a big plate reverb, and save it to 8:16D"). The agent
works through the running app, so every change shows up in the window as it happens. The
status bar shows **AI agent connected**, and Activity lists each change as "AI · …".

Set it up once. **Pedal › AI Agents…** shows these with your path filled in and a Copy button:

```bash
claude mcp add hd500x -- "/Applications/HD500X Editor.app/Contents/MacOS/hd500x-mcp"
```

For Claude Desktop and other MCP apps, add this under `"mcpServers"` in their config (in
Claude Desktop: Settings › Developer › Edit Config):

```json
"hd500x": { "command": "/Applications/HD500X Editor.app/Contents/MacOS/hd500x-mcp" }
```

`hd500x-mcp` is a small relay inside the app bundle. The MCP client starts it, and it passes
messages to the app over a Unix socket in `~/Library/Application Support/HD500X Editor` (only
your user can open it; nothing listens on the network). If the app isn't running, the relay
starts it. **Pedal › AI Agents…** also has a switch to keep agents out.

| Tool | What it does |
|---|---|
| `get_status` | Connection, the slot playing now, its name, unsaved changes |
| `get_tone` | Every block's model, on/off and knob values, and the signal chain (playing now, or any stored preset) |
| `list_presets` | Setlist names, or the 64 preset names in one setlist |
| `list_models` | The 226 models by kind (amp, preamp, cab, fx, reverb, delay…) or name, optionally with knob names |
| `set_model` | Puts an amp, cab or effect in a block (empty FX blocks too); its knobs go to the model's defaults |
| `set_parameters` | Turns several knobs at once (0–1, 0.5 is noon), makes knobs follow EXP 1/2 with heel and toe positions, and sets a cab's mic (by name) and tone settings |
| `switch_blocks` | Switches blocks on or off, and assigns their footswitches |
| `rename_tone` | Renames the sound playing now |
| `set_tempo` | Sets the tempo of the sound playing now (30–240 BPM), as the TAP switch does |
| `rename_setlist` | Renames one of the 8 setlists (kept at once, nothing to save) |
| `list_backups` | The backups in `Documents/HD500X Editor/Backups`, newest first, with their setlist names |
| `restore_backup` | Restores a backup (all setlists, or some) as the app does, returning what it wrote and where the pedal's previous presets were saved; refused while unsaved changes would be lost |
| `save_tone` | Stores it in its slot or another one (the pedal then plays the new copy); the replaced preset is kept in `Documents/HD500X Editor/Replaced` |
| `undo` | Undoes the last change (a whole tool call, or the player's last edit in the window or on the pedal); `redo: true` redoes it |
| `revert_tone` | Throws away unsaved changes |
| `select_preset` | Switches presets; refuses if that would lose unsaved changes, unless told to discard them |

Read-only tools are marked as such, and save, revert, switch and restore as destructive, so MCP clients
that ask before acting can tell them apart. Agents can't yet empty a block, move blocks, change
the routing or the mixer. `switch_blocks` also assigns footswitches, and TEMPO SYNC is set like
any other setting (`"1/8"`, `"Dotted 1/8"`, `"Off"`). Knob values are the pedal's 0–1 positions;
`get_tone` adds each knob's reading (`"display": "350 ms"`, with its range), and `set_parameters`
takes either a position or a reading with its unit (`"350 ms"`, `"-3 dB"`, `"2.5 kHz"`,
`"40% L"`). Settings with choices list them and take a choice's name.

## Building from source

Needs Xcode 26 or later (developed with Xcode 26.6).

```bash
git clone <this repository> && cd hd500x-editor
swift test                      # no pedal needed
./scripts/make-app.sh           # build/HD500X Editor.app, ad-hoc signed for this Mac
open "build/HD500X Editor.app"
```

`./scripts/package.sh` makes the release zip in `dist/`. Without signing settings it's ad-hoc
signed, so other Macs ask people to approve it (step 2 of Install). To sign it with a Developer ID
and have Apple notarize it, set these first:

| Variable | What |
|---|---|
| `DEVELOPER_ID` | The signing identity, e.g. `Developer ID Application: Name (TEAMID)` |
| `NOTARY_PROFILE` | A `notarytool` keychain profile (`xcrun notarytool store-credentials`), or instead: |
| `NOTARY_KEY_PATH`, `NOTARY_KEY_ID`, `NOTARY_ISSUER` | An App Store Connect API key |
| `BUNDLE_ID` | Optional: the app's bundle identifier (default `local.hd500x-editor`) |

On GitHub, the **Release** workflow does the same when you push a tag that matches `VERSION`
(`v0.1.0`), and uploads the zip to a draft GitHub release. Drafts are visible only to the
repository's maintainers, so the signed build doesn't become a public download here.
For a signed, notarized release, add these repository secrets: `DEVELOPER_ID`, `DEVELOPER_ID_P12` (the
certificate and key, exported as .p12, base64-encoded), `DEVELOPER_ID_P12_PASSWORD`,
`NOTARY_KEY_P8` (the API key file, base64-encoded), `NOTARY_KEY_ID` and `NOTARY_ISSUER`.

**CI** skips pushes that only change documentation, and a newer push cancels a run still going.

More: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) (the command-line probe, code layout, roadmap)
and [docs/PROTOCOL.md](docs/PROTOCOL.md) (USB messages and the preset format).

## Acknowledgements

The protocol notes started from [linepix-idev/hd500-editor](https://github.com/linepix-idev/hd500-editor)
(MIT) and were cross-checked against [StarAurryon/lpedit](https://github.com/StarAurryon/lpedit);
everything here was then confirmed on a real HD500X. No code was copied from either project.

## License

Copyright © 2026 irakliShengelia. HD500X Editor is free software: you can redistribute it and/or
modify it under the terms of the GNU General Public License, version 3, as published by the Free
Software Foundation. It comes with no warranty. See [LICENSE](LICENSE).

Line 6, POD and POD HD500X are trademarks of their owners. HD500X Editor is not affiliated with,
endorsed or supported by Line 6 or Yamaha Guitar Group.
