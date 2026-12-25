---
name: gelscribe
description: Make labeled gel and western-blot figures with GelScribe - create a .gelscribe project from a scan, place lane dividers, write lane labels and group rows, set the ladder and its ticks, name bands, stack or place several gels side by side, turn or flip a scan, check the layout and export PDF/PNG/TIFF/SVG. Use whenever the user gives a .gelscribe project or a gel/blot image and asks to label it, add lanes, samples, a ladder or band names, combine gels, or export a figure.
---

# GelScribe

GelScribe turns a gel or blot scan into a labeled figure. A project is a folder ending in `.gelscribe` with
`project.json` and a byte-for-byte copy of each scan (with several figures: `figure-1.json`, `figure-2.json`, … in the
order `figures.json` gives, and no `project.json`; `gelscribe figures P` lists them). Work on it with the `gelscribe`
command-line tool (or the GelScribe MCP tools, if they are connected); both versions of GelScribe, Mac and
Windows/Python, have the same tool.

## Find the tool

- Mac: `/Applications/GelScribe.app/Contents/Helpers/gelscribe`
- Windows installer: `gelscribe-cli.exe` in the install folder (usually `C:\Program Files\GelScribe` or
  `%LOCALAPPDATA%\Programs\GelScribe`).
- Python version: the launcher, with the command as its first word: `./GelScribe.sh edit …` (Mac, Linux) or
  `GelScribe.bat edit …` (Windows).

Run `gelscribe help` once: it lists every option, and it's the reference when this page and the tool differ. Exit
status 0 is done, 1 failed (the message says why), 2 a mistake in the command. A command that worked can still print
warnings (a crop cut to the gel, ticks without a size): read them and pass on what matters. "From GelScribe 1.0.0"
below marks what 0.1.2 and older don't have: check with `gelscribe --version`, and if it's older, tell the user they
can get the new version from GelScribe's GitHub releases rather than working around it. If MCP tools named `gelscribe`
are available instead, the same steps apply (`create_project`, `set_lane_dividers`, `set_lane_labels`,
`find_ladder_bands`, `set_ladder`, `add_band_name`, `render_preview`, `export_figure`).

## Example

A tilted blot with 12 lanes, from scan to figure. The positions come from the ruler (below), never from a guess, and
the user agreed to `--strict off` for the rotation and named the ladder, gel and buffer:

```bash
gelscribe new blot.png -o blot.gelscribe
gelscribe edit blot.gelscribe --strict off --rotate 2.4 --crop 115,138,1703,1083
gelscribe edit blot.gelscribe --auto-lanes 12 --labels "µM: |0{L|P}|10{L|P}|25{L|P}|50{L|P}|100{L|P}|200{P}"
gelscribe edit blot.gelscribe --preset thermo-pageruler-prestained --system bt-4-12-mes --find-ladder 1
gelscribe edit blot.gelscribe --title "Protein X" --name "Protein X@609:arrow"
gelscribe render blot.gelscribe -o check --formats png
```

Rotate and crop first: positions are read in the rotated image, and lanes and ladder bands are searched inside the crop.

## Rules

- Never change the user's image files. GelScribe works on its own copy; write projects and exports where the user asks,
  or next to the image, never over an existing file.
- Keep original pixels (`--strict`) is on in new projects: exports carry the scan's own values. Don't turn it off
  unless the user asks or agrees; rotating (`--rotate`), filling corners and stretching need it off, and GelScribe
  refuses them while it's on. Cropping, `--turn` and `--flip` are lossless and allowed.
- Never guess the ladder. Ask which ladder product, and for protein gels which gel and running buffer, because apparent
  sizes depend on them. Don't decide alone which bands are ladder bands and which are the dye front.
- Never invent sample names. If there are more names than lanes or fewer, say which didn't fit or which lanes are
  blank.
- Dividers and ticks you place are a starting point: tell the user they can drag them in the app.
- If the project is open in GelScribe, ask the user to close it first; the app may save over changes made from outside.
  They reopen it afterwards. Several `gelscribe edit` commands on one project wait for each other.

## Workflow

Positions are image pixels from the top-left corner, x to the right and y down, in the image as GelScribe shows it
(after any turn, flip and rotation). Don't guess them: draw a ruler and read them off.

1. **Look.** `python3 scripts/ruler.py PROJECT_OR_IMAGE ruler.png` (needs Pillow) writes the image cut to the gel's
   crop, with a pixel ruler on the edges, orange grid lines labeled `x,y` across it, and the existing dividers (green),
   ladder ticks (cyan) and band names (magenta). Read every position from the nearest grid label, never from where
   something sits in the picture you were shown: pictures are scaled and padded, and positions read that way come out
   tens of pixels off. In a figure with several gels it shows the gel with the lanes, the one `edit` acts on without
   `--gel`; `--gel N` shows gel N, the one `render --gel N` shows. For a closer look use
   `--region X0,Y0,X1,Y1 --step 25`. After every edit, draw the ruler again and check the marks landed where you meant.
   Put these pictures in a scratch folder, not in the project.
2. **Project.** `gelscribe new SCAN.png -o NAME.gelscribe`. If the scan is upside down or on its side,
   `--turn 90|180|270` (clockwise; do it first, a quarter turn clears the lanes, ticks, names and crop). A tilted gel:
   `--strict off --rotate DEG`, positive counterclockwise; if the membrane was turned over in the transfer,
   `--flip horizontal`. Crop with `--crop X0,Y0,X1,Y1` to just inside the gel, leaving out the dye front if the user
   doesn't want it.
3. **Lanes.** Count wells, faint and empty lanes included. Then `gelscribe edit P --dividers X,X,…` with one x per gap
   between neighbouring lanes (12 lanes: 11 dividers). The strips before the first and after the last divider are lanes
   too. `--auto-lanes N` finds N lanes from the bands in the picture and puts dividers between them. It can be wrong on
   faint or uneven lanes: always draw the ruler afterwards and correct with `--dividers`.
   `gelscribe detect IMAGE --lanes N` suggests positions as JSON; check them the same way.
4. **Labels.** `--labels` takes one entry per lane, separated by `|`; braces put a group label over several lanes:
   - `A|B|C`: three lanes.
   - `µM: |0{L|P}|10{L|P}`: lane 1 (the ladder) blank, then 0 over two lanes labeled L and P, 10 over the next two;
     `µM` titles the group row.
   - `WT{0{L|P}|10{L|P}}|KO{…}`: braces nest; `Strain, µM: …` titles two rows, top first. `\n` breaks a line.
   Long labels: `--label-angle 45` (lane labels) and `--group-angle 45` (group rows). `--title T` sets the title.
5. **Ladder.** `gelscribe presets` lists ladders and their gel systems. With the user's answer:
   `--preset ID --system GEL --ticks Y,Y,…` with one y per ladder band from the top; each tick snaps to the band under
   it in the ladder lane (lanes must exist; `--no-snap` places it exactly) and takes the next size from the list. Leave
   out bands the list doesn't have, and say which ones you skipped.
   From GelScribe 1.0.0: `--preset ID --system GEL --find-ladder LANE` ticks every band it finds in that lane and sizes
   them from the top as guesses. Use it as a first pass only: render, compare the ticks with the ladder's band pattern,
   and tell the user the sizes are unconfirmed. A missed or extra band shifts every size below it (less likely for
   PageRuler Prestained, which GelScribe recognizes by the spacing of its bands).
6. **Band names.** `--name "Protein X@Y"` (optionally `:arrow`, `:tick`, `:bracket` or `:none`) names the band at row
   Y. Repeat `--name` for more. To reuse another project's labels, ladder and names, `--scheme-from OTHER`: the names
   arrive at the old gel's rows, so place them again.
7. **Check.** `gelscribe render P -o FOLDER/check --formats png` (a scratch folder that exists), open the PNG and look:
   every divider in a gap, labels over their lanes, ticks on ladder bands, no text running into other text. If labels
   collide, offer the user the fixes rather than picking one: shorter labels, an angle, or a wider gel in the app's
   Figure tab.
8. **Export.** `gelscribe render P -o STEM --formats pdf,png,tiff,svg`. PNG and TIFF are written at the gel's own
   resolution (`--dpi native`); another `--dpi` resamples the gel, so ask first. In a project with several figures the
   files are named after the figure. `gelscribe verify P` checks that the images still match their recorded
   fingerprints.

`edit` options can be combined in one call, and each call saves the project. Report what you placed: lane count, the
label-to-lane table, the ladder and its ticks, anything skipped, and where the files are.

## Measuring bands

From GelScribe 1.0.0. Only when the user asks for numbers; never add boxes to a project on your own.

- `--measure X,Y:NAME` puts a box around the band at that point (found from the image), `--box X0,Y0,X1,Y1:NAME` adds a
  box with the corners you give, `--clear-boxes` removes them all, `--gel N` scopes them to gel N.
- `--measurements out.csv` writes one row per box (`-` prints the table): lane, sample (what the lane's labels say, as
  "10 µM, L"), area, mean, background, signal and saturated pixels, in the image file's own values. Signal is the sum
  over the box of pixel minus background toward the band; background is the median of a 3 px border (`--box-border PX`,
  or `--box-background none`). From GelScribe 1.0.1, `--box-background above-below` takes the average right above and
  below the box instead, for bands in a smeared lane; say so when you use it, and don't mix methods in one comparison.
- `--loading-control NAME` marks the boxes with that name as the loading control; `--measurements` then adds
  `loading_control`, `loading_signal` and `normalized` (signal over the control in the same lane). Give every control
  box the same name, one a lane. `--loading-control none` takes it off. Only when the user asks to normalize.
- Report the box corners with the numbers so the user can check them in the app (Measure tool, M), and pass on any
  warning: saturated pixels mean the signal is too small. Say when the image is 8-bit or a JPEG. Do not normalize,
  compare or interpret the numbers unless asked; that analysis is the user's.

## Several gels

- `--add-gel SCAN` stacks another gel or piece of a cut membrane under the first, which keeps the lanes. Added gels
  start with Keep original pixels off so they can be lined up: `--gel N --align auto` (N counted from the top) fits gel
  N to the lanes; `--gel N --shift PX --scale S` sets it by hand. `--gel N` also scopes `--crop`, `--ticks`, `--name`,
  `--rotate`, `--turn`, `--flip` and `--strict` to that gel. Stacked gels all use the lanes of the first one, so set
  `--dividers` and `--auto-lanes` without `--gel`.
- Two channels of one membrane (LI-COR, from GelScribe 1.0.0): `gelscribe new SCAN.zip` takes the scanner's zip with
  `X_700.TIF` and `X_800.TIF` in it, and makes both gels and their colour overlay. `--channels 700` or `800` takes one,
  `--no-overlay` leaves the overlay out. The two channels are linked as one scan: crop, rotation and ladder ticks are
  shared. `--gel N --same-scan-as M` links two gels like that, `none` unlinks them. `--gel N --linked on|off` does the
  same for an overlay and the two scans it was made from.
- From two separate files: `gelscribe edit P --add-gel X_800.TIF --add-overlay 1,2` adds the second scan and a colour
  gel made from gel 1 (red) and gel 2 (green), lined up with gel 1. The two must be gray and the same pixel size. The
  colour gel is a new file in the project; say so, and that each channel's brightness starts at its gray gel's range
  (the tool has no option to change it; that is done in the app).
- `--arrangement side-by-side` puts the gels left to right instead (radioactive gels), each with its own lanes
  (`--gel N --dividers …`), numbered across the figure; `--align auto` then sizes gels by shared ladder bands.
- `--order 2,1`, `--remove-gel N`, `--own-ladder on`, `--separator black|white|#RRGGBB`, `--separator-width PT`.

## Several figures

From GelScribe 1.0.0. One project can hold several figures, each with its own gels, lanes, labels and ladder.

- `gelscribe edit P --add-figure SCAN --figure-name T` adds one (a LI-COR zip too, with `--channels`), and prints its
  number. `--remove-figure N` and `--figure-order 2,1,3` each go in a command of their own.
- `--figure N` says which figure `edit`, `render` and the ruler work on; without it, figure 1.
- `gelscribe figures P` lists them, `gelscribe render P --all-figures -o FOLDER` exports them all.

## Troubleshooting

- "wants rows inside the gel": a y outside the image or the crop; read it off the ruler again.
- Ticks not snapped ("no lanes yet"): place the lanes first, then the ticks.
- "Another edit is still running" or "was changed by another program": wait or ask the user to close the project, then
  run the command again. Nothing was written.
- HEIC scans: the Mac app opens them; the Python version and `ruler.py` don't, so convert to PNG first
  (`sips -s format png in.heic --out out.png` on a Mac) when the user agrees.
- 32-bit and CMYK images are refused; ask the user for a 16-bit or 8-bit export from the scanner software. The one
  exception (from GelScribe 1.0.0): a gray floating-point TIFF whose values are all whole counts from 0 to 65535, such
  as LI-COR Image Studio's raw `_700.TIF` / `_800.TIF`, opens as 16-bit. It starts at the Auto brightness range with
  the band polarity guessed from the picture (`display.bands_dark` in `project.json`); tell the user both are guesses.
