# Protocol and preset format

What HD500X Editor knows about how the POD HD500X talks over USB and stores presets, and where
each piece was confirmed. The code is in `Sources/HD500XKit`.

## Model names

The pedal reports models and parameters as numbers. The names come from two places:

- **Built in:** the 11 FX categories, and the amp knobs. The six amp knobs on the pedal, left to
  right, set parameter slots `03 00 01 02 04 05` (DRIVE BASS MID TREBLE PRES CH VOL), not
  `00`–`05`. Full amps also have MASTER `0B`, SAG `08`, HUM `07`, BIAS `09`, BIAS X `0A`.
  Two amps and their preamp-only versions (`0x0007006F`/`70`, `0x00070079`/`7A`) differ.
- **Read from POD HD500X Edit, if it's installed:** all 226 model names (91 amps, 21 cabs, 114 FX),
  each amp's own knob labels (e.g. CUT instead of MID), every FX parameter name, and a picture of
  every model. Nothing is copied into this project; the app reads
  `/Applications/Line6/POD HD500X Edit.app` at launch, and each picture when it's shown.
  The editor doesn't need to run, and it isn't changed. Set `HD500X_EDITOR_APP` for another
  location.

How the editor's data is read (`Sources/HD500XKit/LineSixEditorReader.swift`):

- The string table `Resources/PODX4Edit.lang` maps four-letter codes to names.
- In the program's constant data, the amp and cab records tie each model type to its code, and the
  FX lists pair codes with model types.
- FX parameter definitions live in a table (`FXModels`) that the program fills at startup with
  plain store instructions, so the reader rebuilds it by replaying those stores. Each entry is
  0x31C bytes: the picture at +0x38, then up to 6 main knobs (0x4C bytes each), then up to 5
  secondary settings (0x34 bytes each; e.g. LO FREQ, TEMPO SYNC). Each holds the parameter id at
  +0, float (1) or integer (0) at +4, its type code at +0x10 and its name code at the end.
- Pictures are PNGs in `Resources/App.imb` (`LineSixPictures.swift`): `"XGIM"`, the index offset and
  count, then 20-byte big-endian index entries (id, offset, size, frames). Amp and cab records hold
  their picture as `0x0001nnnn` 8 bytes after the model's code; FX entries hold it at +0x38.

Checked against your own presets: all 6,144 blocks and 13,769 parameters in a 512-preset backup
get a name, and the Swift reader matches an independent decode made with a disassembler.
`hd500x-probe models --all` lists everything.

### Real units

The pedal stores knobs as 0–1. POD HD500X Edit turns them into readings from each parameter's
type code (`Sources/HD500XKit/Units.swift`):

- **Main knobs** go through `SetKnobEditPropertiesFromType`. Every type is a straight line from
  0–1 onto a range: 5/6/7 ±12/±11/±18 dB, 8 −96…0 dB, 9 −80…0 dB, 10 0…24 dB, 11 75…1400 Hz,
  13/14 0.1…15 Hz, 15 0…3520 Hz, 16 20…2000 ms, 17 0…200 ms, 18 0…800 ms, 19 0…4000 ms,
  20 ±24 semitones, 22 pan, 26 20…500 Hz, 27 5…20 kHz. Others, and amp knobs, are 0–100 %. The
  cab panel gives LOW CUT type 26 (20–500 Hz).
- **Secondary settings** are menus (`SetMenuPropertiesFromType`, 30 types): choices at even steps
  of 0–1 (e.g. Triangle/Sine/Square at 0, 0.5, 1; 75 Hz…1400 Hz at 0, 0.125…0.875), or whole
  numbers for the harmonizer: KEY 0–11, SCALE 0–7, SHIFT −8…8 ("-9th" … "None" … "9th"). The
  translated words come from the editor's `MENU` strings.
- **TEMPO SYNC** isn't a stored parameter: it's block byte 9 (Stereo Delay's SYNC RIGHT is byte 10),
  read by `L6X4E_Patch::GetModelParam`. 0 is off; 2–20 are whole note to 1/64 triplet, and the
  editor reads 1 or anything above 20 as a quarter note. The pedal keeps the byte when the model
  changes, so it only counts on models with TEMPO SYNC. While it's on, TIME/SPEED knobs follow the
  tempo as that note. Line 6's editor sets it with `0x14 [0, item, note]` (SYNC RIGHT: `0x31`), and
  the pedal reports changes the same way. Turning it on also moves the TIME/SPEED knob's value,
  heel and toe to the note's time at the current tempo, without reporting it; turning it off leaves
  them there.
- **Footswitch** is block byte 12 (0 none, 1–8 FS1–FS8, 9 the EXP toe switch), set and reported
  with `0x32 [0, item, switch]` (id 0x3F200018 in Line 6's editor).

Every FX parameter in POD HD500X Edit 2.27 has a known knob or menu type (checked by a test).

Parameter IDs are knob slots (`0x3F1000nn` = slot `nn`), not meanings: slot 01 is DRIVE on a
distortion but DECAY on a reverb.

### Cab settings

A cab has a MIC (one of 8) and E.R., LOW CUT, RES LEVEL, THUMP and DECAY (0–1), one set per path.
They aren't block parameters: the pedal and POD HD500X Edit treat them as preset settings, sent
and pushed as `0x16 [0, isFloat, setting, value]` (`Sources/HD500XKit/CabSettings.swift`).
Setting numbers and storage come from POD HD500X Edit's `L6X4E_Patch::GetSysParam`:

| setting | number (A/B) | stored in the preset |
|---|---|---|
| MIC | `0x34`/`0x35` (int) | byte `0xFF8`/`0xFF9`, 0–7 |
| E.R. | `0x32`/`0x33` | f32 `0xD4C`/`0xD54` |
| LOW CUT, RES LEVEL, THUMP, DECAY | `0x57`–`0x5E`, alternating A, B | f32 values of the cab block's records 0–3 (their ids are 0) |

All 1,026 cab blocks in a full backup fit: mics 0–7, every other value 0–1. Mic names and
pictures come from POD HD500X Edit's mic records, which sit just before the cab records.

## Why no Line 6 driver is needed

The pedal's editor channel is a vendor-specific USB interface (interface 1, bulk endpoints
0x01/0x81). macOS has no class driver for it, so an app can open it from user space through Apple's
IOUSBHost framework. On this Mac the Line 6 kexts are installed but can't load (Apple Silicon only
loads third-party kexts in Reduced Security mode, and the auxiliary kernel collection is empty).
That is what keeps the interface free. If the Line 6 driver were ever enabled, it would claim
interface 1. `hd500x-probe list` shows who owns each interface.

Audio over USB (interface 0) is out of scope. Use the pedal's analog outputs, or a separate audio
driver.


## Protocol in one screen

```
USB packet : [n][0][t][0] + n data bytes (n ≤ 60 when sending)   t = 1 first, 4 continuation
message    : word0 = (words-1) | 0x000A0000 | 0x40<<24           little-endian 32-bit words
             word1 = cmd<<24 | 0x08<<8 | 0x01                    replies swap address bytes 3 and 5
read sound : 0x00 [0xFFFFFFFF]        → 0x01 + 4096-byte body
read slot  : 0x00 [(set<<16)|preset]  → 0x01 + body
global     : 0x21 [id]                → 0x22 [0, id, value]       id 8 preset, 9 setlist
live edits : 0x11 model, 0x13 bypass, 0x2D/2E/2F param value/heel/toe, 0x16 preset setting
             (pushed by the pedal; the same layouts sent by the editor change the sound, no reply)
  knob     : 0x2D [0, item, 1, paramID, f32]   (0 + int32 for ids 0x3F0018nn)
  sync     : 0x14 [0, item, note]   (0 off, 2–20 whole … 1/64 triplet; SYNC RIGHT is 0x31)
  switch   : 0x32 [0, item, footswitch]   (0 none, 1–8 FS1–FS8, 9 EXP toe)
  heel/toe : 0x2E / 0x2F, same layout as a knob
  pedal    : 0x30 [0, item, 0, paramID, controller]   controller 0 none, 1 EXP 1, 2 EXP 2
  setting  : 0x16 [0, isFloat, setting, value]   cab: mic 0x34/35, E.R. 0x32/33, 0x57–0x5E (A, B alternating)
  select   : 0x27 [preset], then 0x20 [0, 9, set], 0x20 [0, 8, preset]
write body : 0x02 [dest] + 4096-byte body → 0x03 [status]          status 0 = done
             dest 0xFFFFFFFF = sound playing now only; (set<<16)|preset = stored slot
```

The write messages are the ones Line 6's POD HD500X Edit 2.27 sends: the `L6GBCIComm` functions
in its program (`SetP18ModelParamActualValue`, `EnableModel`, `LoadModel`, `WriteTone`,
`SetCurrentPatch`) name them. `WriteTone` waits up to 2 s for the 0x03 status and tries 5 times;
`HD500XKit` does the same.

Sources:

- [linepix-idev/hd500-editor](https://github.com/linepix-idev/hd500-editor) (MIT): `docs/protocol.md` and
  `docs/preset-format.md`, reverse-engineered from the official v2.27 editor and tested on an HD500X
  under Windows.
- [StarAurryon/lpedit](https://github.com/StarAurryon/lpedit) and
  [lpedit-lib](https://github.com/taskforcesh/lpedit-lib) (GPL/LGPL): an independent HD500X capture-based
  implementation. Its message sizes and command bytes are cross-checked in the tests.

No code was copied from either project, and their LGPL-3.0 model/parameter tables aren't used:
names are read from your own copy of POD HD500X Edit instead.

### Confirmed on a real HD500X (beyond the published docs)

- The HD500X announces **512-byte** IN packets (the HD500 uses 64). Outgoing packets stay at 60 data bytes.
- Replies swap the address bytes as documented: `[len][len] 0A 08 01 40 00 <cmd>`.
- `0x28 [set]` → `0x29 [set u32][name 16 bytes]`: setlist name, space-padded.
- `0x2A [set u32][name 16 bytes]` → `0x2B`: renames a setlist (kept by the pedal at once). Sent
  space-padded like the names the pedal returns, and read back with `0x28` to check.
- `0x16 [0, 1, 0x17, BPM float]` sets the tempo of the sound playing (no reply), as Line 6's editor
  does from its TAP button. It lands at preset offset 0xD58 and marks the preset edited. Global
  setting 0x17 isn't the tempo: it reads 0, and writing it with `0x20` changes nothing.
- Global settings 0x00–0x02, 0x08, 0x09, 0x0B–0x29 answer; 0x03–0x07 and 0x0A don't. 0x02 is the
  reference pitch as an integer (440).
- Edit-buffer reads include current footswitch on/off states. Slot reads return the saved preset.
- Across 512 presets: amps are `0x0007xxxx`, cabs `0x0107xxxx`, FX `0x02ccxxxx` (11 categories:
  00 Dynamics, 02 Delay, 03 Modulation, 04 Reverb, 05 Distortion, 06 Wah, 07 Volume/Pan,
  08 FX Loop, 09 Pitch, 0A Filter, 0C Preamp/EQ).
  Amps and cabs use lanes **7 (path A) and 8 (path B)**. Block byte +7 is always 5.
- Parameter IDs `0x3F0018nn` hold **signed integers** (Pitch: the harmonizer's KEY, SCALE, SHIFT).
  SHIFT is stored as −8…8: a backup holds −5, −4, −2, −1 and 2–5.
  `0x3F1000nn` and `0x3F0100nn` are floats.
  Controller value **3** occurs; its meaning is unknown.
- **Pushed vs. replied:** byte 4 (client) is 1 on replies to our requests and 0 on everything the
  pedal pushes by itself. Only client-1 messages can answer a request.
- Pushed events, as captured from the pedal (payload words after the header):

  | Cmd | Payload | Meaning |
  |---|---|---|
  | `0x2D` | `0, item, 1, paramID, f32` | knob turned (the six panel knobs report as Amp A, item 0) |
  | `0x13` | `0, item, on` | block on/off (footswitches: items 4–11 = FX1–FX8) |
  | `0x11` | `0, item, modelType` | model changed (item 1 = Cab A, 3 = Cab B, as documented) |
  | `0x14` / `0x31` | `0, item, note` | TEMPO SYNC / SYNC RIGHT note (from Line 6's editor; read back on an HD500X) |
  | `0x32` | `0, item, footswitch` | footswitch assignment (from Line 6's editor; read back on an HD500X) |
  | `0x16` | `0, vtype, settingID, value` | preset setting. A cab change is followed by a burst: ints 0x34/0x35, floats 0x32/0x33, 0x57–0x5E |
  | `0x35` | `0, pedal, f32` | **expression pedal** (not in the docs), position in 1/255 steps; pedal 2 seen |
  | `0x23` | — | preset change starting |
  | `0x2C` | `set` | setlist selected (0-based) |
  | `0x27` | `preset` | preset selected (0-based index, 0 = 1A) |
  | `0x01` | 4096-byte body | the newly selected preset, pushed in full right after `0x27` |

  `0x2E`/`0x2F` (heel/toe) didn't appear in the captured session.
- **Writes, all checked by reading back:** 0x2D knob, 0x2E heel, 0x30 pedal assignment (layouts
  from POD HD500X Edit's `SetP18ModelParamHeelValue`/`ToeValue`/`ControllerAssignment`; 0x2F toe
  shares the heel layout), 0x16 cab settings on Cab A (all six; `L6GBCIComm::SetSysParam`), 0x13 on/off, 0x11 model (the block's
  knobs reset to the new model's defaults; position, lane, footswitch and on/off stay), 0x27 +
  0x20 preset switching, and 0x02 to the edit buffer and to a slot. The pedal sends no reply to
  0x2D/0x13/0x11 and doesn't echo them back. Writing the edit buffer gets only the 0x03 status;
  no preset is pushed. Switching amp A off also switches cab A off and pushes a burst of 0x16
  preset settings.
- **0x13 is only safe as a change.** "Off" (0) for a block that's already off does nothing, but
  "on" (1) for a block that's already on switches it **off**. Everything here sends 0x13 only when
  the block's state actually changes, judged from a fresh read of the edit buffer.
- **0x11 fills an empty FX block** with a model (it gets lane "pre", on). It can't empty one:
  0x11 with the empty type `0x020DFFFF` leaves the bogus model `0xF1EFFFFF` in the block. Empty
  blocks in stored presets keep their old position, footswitch and knob bytes; only the model
  type says they're empty.
- A stored slot and the edit buffer of the same preset differ in each block's on/off byte (+8)
  and around 0xC32. 0xC32 changes with the expression pedal (0–127). Everything else differs
  only after an edit.

### Implementation note

An IOUSBHost interface connection serves one call at a time. A blocking read on the IN pipe
(the pedal never talks first) therefore stalls every other call. All transfers are enqueued
asynchronously, with completions on a private serial queue.

