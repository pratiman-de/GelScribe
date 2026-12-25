# GelScribe

GelScribe makes labeled figures from scans of gels and western blots. You mark the lanes, type the lane labels, click
the ladder bands and name the bands you care about. GelScribe lays out the figure and exports it as PDF, TIFF, PNG or
SVG.

![A labeled blot exported from GelScribe](docs/images/figure.png)

- The gel goes into the figure exactly as it was scanned: same pixel values, same bit depth and color space, nothing
  resampled. You can turn that off to straighten a scan or apply brightness and contrast, and the exported file then
  records what was done.
- Lane labels, with groups over several lanes, are typed as one line of text.
- One figure can stack several gels or put them side by side, and one project can hold several figures.
- Bands can be measured and divided by a loading control.
- It opens the raw TIFFs and the zip that LI-COR Image Studio exports, and can merge the 700 and 800 channels.
- A command-line tool makes the same figures without opening a window.

There is a Mac app, and a Python version for Windows, Linux and older Macs. They read the same project files.

## Contents

[Download](#download) · [Make a figure](#make-a-figure) · [Label notation](#label-notation) ·
[Keep original pixels](#keep-original-pixels) · [Several gels in one figure](#several-gels-in-one-figure) ·
[Several figures in one project](#several-figures-in-one-project) · [Measuring bands](#measuring-bands) ·
[Keyboard shortcuts](#keyboard-shortcuts) · [Project files](#project-files) · [Command line](#command-line) ·
[Use with an AI assistant](#use-with-an-ai-assistant) · [Python version](#python-version) ·
[Building from source](#building-from-source)

## Download

Get the latest version from [Releases](../../releases/latest).

### Mac

For macOS 26 or later on Apple silicon. Download `GelScribe.dmg`, open it and drag GelScribe into Applications.

The app isn't notarized, so macOS blocks the first launch. Open it once, then go to System Settings › Privacy &
Security and click Open Anyway. If macOS says GelScribe "is damaged and can't be opened", it isn't: that's how recent
macOS reacts to downloaded apps that aren't notarized. Run this once in Terminal, then open it as usual:

```bash
xattr -dr com.apple.quarantine /Applications/GelScribe.app
```

### Windows

Download `GelScribe-Setup.exe` and run it. It installs GelScribe for you alone without admin rights, or for everyone if
you choose that, and adds a Start menu shortcut. The program isn't signed, so the first time Windows SmartScreen shows
"Windows protected your PC": click More info › Run anyway. The installer also puts `gelscribe-cli.exe`, the
[command-line tool](#command-line), in the install folder.

### Linux, Intel and older Macs

Use the [Python version](#python-version). On this page click Code › Download ZIP, unzip it, open the `python` folder
and start `GelScribe.sh` on Linux or `GelScribe.command` on a Mac. It needs Python 3.11 to 3.14.

It has the same tools as the Mac app, except for HEIC images, access for AI assistants, and outlining a band with
Apple's model.

### Updates

GelScribe checks GitHub once a day for a newer release, and sends nothing but that request. The Mac app, and GelScribe
installed with `GelScribe-Setup.exe` on Windows, offer to install the update for you. They only accept updates signed
with GelScribe's own key. Everywhere else GelScribe offers a link to the download.

To check by hand, choose Check for Updates… in the GelScribe menu on the Mac or in the Help menu of the Python version.
The daily check can be turned off in Settings (the General tab on the Mac). Version 0.1.2 and older can't install
updates, so download this version by hand once.

## Make a figure

`docs/example-blot.png` is a made-up blot you can practice on. The figure at the top of this page was made from it.
GelScribe has it built in as a finished figure: click Try an Example in an empty window, or choose File › Open Example.
You get a copy, so change anything you like.

The steps follow the tabs from left to right: Figure, Lanes, Ladder, Names, Measure, Export.

1. **Open the scan.** Drop a PNG, TIFF or JPEG on the window. The Mac app also opens HEIC. Color images stay in color. A
   scanner's raw TIFF that stores its counts as floating-point numbers, as LI-COR Image Studio writes them, opens as the
   16-bit counts it holds, and so does the zip Image Studio exports. Other 32-bit images and CMYK images are not
   supported.
2. **Straighten and crop**, if the scan needs it. Press R and drag along a row of bands that should be level. Turning
   the image resamples it, so GelScribe asks before it turns [Keep original pixels](#keep-original-pixels) off.
   Suggest Angle, under Rotate & Flip in the Figure tab, measures the tilt from the bands and proposes an angle.
   Then press C, drag the edges in and press Return.
3. **Mark the lanes.** Press L and click once in each gap between lanes. Or click Find Lanes and check the dividers it
   places.
4. **Label them.** Type the labels into Quick labels in the Lanes tab, for example
   `µM: |0{L|P}|10{L|P}|25{L|P}`, or fill in the fields below it one at a time. [Label notation](#label-notation)
   explains the braces. You can also make a group without them: drag across the lanes above the gel and type the text
   that goes over them.
5. **Mark the ladder.** Pick your ladder in the Ladder tab, press K and click its bands from the top. Or click Find
   Bands there: it ticks every band in the ladder's lane and guesses the sizes, so check each one. When you
   correct a guess, the guesses around it follow.
6. **Name bands.** Press N and click a band.
7. **Export** from the Export tab or the Export menu. PNG and TIFF come out at the gel's own resolution unless you pick
   another in Export › PNG and TIFF Resolution. To start every new project at 300 dpi, say, set it in Settings › General
   (Edit › Settings… in the Python version).

Every change can be undone, and the original image file is never modified. GelScribe opens in dark mode; View ›
Appearance switches it to light.

There are also two longer tutorials: [one blot from scan to figure](docs/tutorial.md) and
[several gels in one figure](docs/multi-gel.md). They were written for version 0.1.2, so some buttons and names are
different now.

## Label notation

Lane labels are one line of text with one entry per lane, separated by `|`. Braces put lanes under a shared label,
which adds a row above the lane labels.

| Typed | Result |
|---|---|
| `A\|B\|C` | Three lanes labeled A, B and C. |
| `0{L\|P}\|10{L\|P}` | 0 over the first two lanes and 10 over the next two, with L and P on each pair. |
| `µM: \|0{L\|P}\|10{L\|P}` | The same, with lane 1 (the ladder) left blank and the row titled µM. |
| `WT{0{L\|P}\|10{L\|P}}\|KO{0{L\|P}\|10{L\|P}}` | Braces nest: three rows, with WT and KO on top. |
| `Strain, µM: WT{…}\|KO{…}` | Titles for two rows, top row first. |
| `Control\nonly` | `\n` starts a second line inside a label. |

You can type the labels before or after placing the lanes, and change them later in the Lanes tab or by
clicking a label on the figure.

Long labels can be turned so they don't run into each other: set Angle under Quick labels, or use the 0°, 45° and 90°
buttons there. Group labels, the ones over several lanes, have their own Angle in their row's card, and their underline
stays level. GelScribe warns you in the same tab when labels of neighboring lanes overlap.

## Keep original pixels

Every new project starts with Keep original pixels on. The exported gel then has the scan's original values, bit depth
and color space, and is never resampled. Cropping is allowed, since it only selects pixels, and so are Turn and Flip
(for a membrane that was turned over in the transfer), which only move them. Brightness and contrast still work but
change only the screen, as in ImageJ before you press Apply.

Turn it off in the Figure tab, under Original pixels, when you need to rotate the scan by a small angle, fill the
corners a rotation uncovers, stretch a gel into line with another, or put brightness and contrast into the exported
figure. GelScribe asks before doing any of these while it's on. Each export then carries a note saying what was changed
(rotation, display range, crop, stretch), which ladder was used, and the SHA-256 of the original image.

With several gels in a figure, each has its own switch. A gel you add starts with it off, so it can be stretched into
line. The toolbar badge reads Original pixels when every gel keeps its pixels, Adjusted pixels when none does, and Mixed
otherwise. The gels that keep their pixels have to be stored the same way, with the same bit depth and color.

## Several gels in one figure

![A membrane cut in two, with the loading control below](docs/images/gels-01-figure.png)

A figure can stack scans that share the same lanes: the pieces of a membrane cut for different antibodies, or a loading
control blotted from a second gel of the same samples. Start with one gel, then choose File › Add Gel… to put the next
one underneath. You can also drop several images on an empty window. GelScribe finds each gel's lanes and lines them up
with the first gel's. The line between the gels can have any color and thickness.

A switcher above the canvas shows the whole figure or one gel on its own, and the tools work on the gel that is chosen.
Each gel keeps its own crop, rotation, brightness and contrast, ladder ticks and band names. You can move a gel by hand
or drag the gels into another order.

**Side by side.** Gels that were run separately, such as radioactive gels, can sit next to each other. Each then has
its own lanes, one row of lane labels runs across all of them, and GelScribe lines them up by their ladder bands and
sizes them to match.

**Two-channel fluorescence scans.** Open one channel of a LI-COR scan (its 700 or 800 file, or the zip they come in) and
GelScribe offers to add the other, plus a color gel that merges the two in red and green. Each channel has its own
brightness and contrast. The channels are linked, so a crop, rotation or ladder tick set on one goes to the other. File
› Add Overlay… merges any two gray scans of the same size.

## Several figures in one project

A project can hold several figures, for example all the blots of one experiment, each with its own gels, lanes, labels
and export settings. File › New Figure… adds one from an image, and Duplicate Figure copies the one you're working on.
With more than one figure, a column on the left shows a small picture of each (View › Show Figures).

- Click a figure to work on it. The canvas, the tools and the exports are about that figure.
- Double-click its name to change it. Until you do, a figure goes by its title.
- Drag a figure up or down to change the order.
- To copy a figure to another project, right-click it and choose Copy Figure, then right-click the column in the other
  project and choose Paste Figure. It goes in at the end, with its images. Pasted into an empty window, it starts a new
  project.
- File › Export All Figures… asks for a folder and the formats, and writes one file per figure and format, named after
  the project and the figure. The folder panel says which figures have ladder sizes that are still guesses.

Undo brings back a figure you deleted. The last figure of a project can't be deleted.

## Measuring bands

Press M and click a band. GelScribe puts a box around it, which you can move and resize, or you can draw a box yourself
by dragging. A box GelScribe proposed is dashed until you move it or confirm it. Boxes are saved with the project and
never appear in the figure or in an export.

The Measure tab lists each box with its signal: the sum, over the box, of how far each pixel is from the background
toward the band. The background is the median of a 3 pixel border around the box. You can change the width of the border
or turn the background off. For a band in a smeared lane, choose Above and below: it takes the average of the pixels
right above and right below the box, where the border would also count the clean gel beside the lane. If another band is
that close, keep the border. GelScribe 1.0.0 doesn't know this setting and uses the border instead, so it shows other
numbers for such a project. Export CSV… writes the area, mean, background, signal
and number of saturated pixels of every box, in the image file's own values.

Pick a box under Loading control and every other signal is also shown divided by the control in its lane. The boxes with
the same name, or in the same row, are taken as the control too. A lane with no control, or with one that has no signal,
gets no normalized value.

Measure the original image. An 8-bit or JPEG copy has lost levels, a band with saturated pixels reads too low, and a gel
straightened with Keep original pixels off has resampled pixels. The Measure tab says so when one of these applies.

In the Mac app on macOS 27, "Outline with Apple's model" has Apple's on-device image model propose the box. The numbers
are computed from the box in the same way.

GelScribe doesn't fit lane profiles, separate bands that overlap, or run statistics.

## Keyboard shortcuts

Tools take a single key:

| V | R | C | L | K | N | M | H |
|---|---|---|---|---|---|---|---|
| Select | Straighten | Crop | Lane Dividers | Ladder Ticks | Band Names | Measure | Pan |

| Command | Mac | Windows, Linux |
|---|---|---|
| Export PDF | ⌘E | Ctrl+E |
| Copy Figure | ⇧⌘C | Ctrl+Shift+C |
| New Gel with These Labels | ⇧⌘N | Ctrl+Shift+N |
| Copy Labels, Paste Labels | ⌥⌘C, ⌥⌘V | Ctrl+Alt+C, Ctrl+Alt+V |
| Paste Labels and Positions | ⌥⇧⌘V | Ctrl+Alt+Shift+V |
| Bigger Text, Smaller Text | ⇧⌘=, ⇧⌘− | Ctrl+Shift+=, Ctrl+Shift+- |
| Zoom to Fit, Actual Pixels | ⌘0, ⌘1 | Ctrl+0, Ctrl+1 |
| Zoom In, Zoom Out | ⌘+, ⌘− | Ctrl+=, Ctrl+- |
| Show or Hide Guides | ⌘' | Ctrl+' |
| Show or Hide Inspector | ⌥⌘I | Ctrl+Alt+I |
| Show or Hide Figures | ⌥⌘1 | Ctrl+Alt+1 |
| Brightness & Contrast | ⇧⌘B | Ctrl+Shift+B |

Scroll, or hold Space and drag, to pan. Pinch or ⌘-scroll (Ctrl-scroll on Windows and Linux) to zoom. Return finishes a
crop and Esc cancels it. The tool keys and menu shortcuts can be changed in Settings › Shortcuts in the Mac app and in
Edit › Settings… in the Python version.

## Project files

A project is a folder ending in `.gelscribe` that holds `project.json` and a copy of each gel's original image. If two
gels have the same file name, the second copy is saved as `name_1.png`, the next as `name_2.png`, so no copy overwrites
another. The Mac app shows the folder as a single file. In the Python version it's an ordinary folder, which you open
with File › Open Project Folder… or by choosing its `project.json`.

A project with several figures holds `figure-1.json`, `figure-2.json` and so on, and `figures.json` with their order,
instead of `project.json`. GelScribe 0.1.2 and older refuse to open such a project ("no project.json"), so they can't
save it with figures missing. Take it back to one figure and they open it again.

## Command line

Both versions have the same command-line tool. It makes, edits and renders projects without opening a window. From the
`docs` folder, this makes the figure at the top of this page, without its brightness and contrast:

```bash
gelscribe new example-blot.png -o blot.gelscribe
gelscribe edit blot.gelscribe --strict off --rotate 2.4 --crop 115,138,1703,1083
gelscribe edit blot.gelscribe --auto-lanes 12 --labels "µM: |0{L|P}|10{L|P}|25{L|P}|50{L|P}|100{L|P}|200{P}"
gelscribe edit blot.gelscribe --preset thermo-pageruler-prestained --system bt-4-12-mes --find-ladder 1
gelscribe edit blot.gelscribe --title "Protein X" --name "Protein X@609:arrow"
gelscribe render blot.gelscribe --formats pdf,png
```

Where the tool is:

- **Mac app:** inside the app, at `/Applications/GelScribe.app/Contents/Helpers/gelscribe`.
- **Windows, installed:** `gelscribe-cli.exe` in the install folder.
- **Python version:** the launcher runs it when the first word is a command, as in
  `./GelScribe.sh render blot.gelscribe`, or `GelScribe.bat render blot.gelscribe` on Windows. To type `gelscribe` from
  any folder, add the GelScribe folder to your PATH on Windows. On a Mac or Linux, link the script into a folder on your
  PATH: `ln -s "$PWD/GelScribe.sh" ~/.local/bin/gelscribe`.

Positions are in pixels of the straightened image. `--find-ladder 1` ticks the bands it finds in lane 1 and guesses
their sizes, so check them in the render. `gelscribe help` lists everything. These are the main options of `edit`:

| Options | What they do |
|---|---|
| `--auto-lanes N`, `--labels TEXT` | Place the lanes and label them. |
| `--title TEXT`, `--name TEXT@Y` | The figure's title, and a name for the band at a height. |
| `--ticks Y,Y,…`, `--find-ladder LANE` | Tick the ladder at these heights (each tick snaps to the band there), or tick every band found in a lane, with sizes as guesses to check. |
| `--label-angle`, `--group-angle` | Turn the lane labels or the group labels. |
| `--turn`, `--flip none\|horizontal\|vertical\|both` | Turn or mirror the scan without resampling. |
| `--strict on\|off` | Keep original pixels. `--rotate` needs it off. |
| `--rotate DEG`, `--crop X0,Y0,X1,Y1` | Straighten and crop. A positive angle turns the gel counterclockwise. |
| `--add-gel`, `--remove-gel`, `--order`, `--shift`, `--own-ladder` | Add, remove, reorder and place the gels of a figure. |
| `--gel N` | The gel the other options act on. |
| `--separator`, `--separator-width` | The line between gels. |
| `--add-overlay RED,GREEN` | Merge two gray gels of the same size into a color gel. Gels are numbered from the top. |
| `--same-scan-as` | Link two channels of one scan. |
| `--measure X,Y:NAME`, `--box X0,Y0,X1,Y1:NAME` | Box the band at a point, or add a box of your own. |
| `--measurements out.csv` | Write the table of measurements (`-` prints it). |
| `--add-figure IMAGE`, `--figure N`, `--figure-order` | Add a figure, choose the one to act on, change the order. |

`figures P` lists the figures of a project, and `render P --all-figures` exports them all. `detect` suggests lanes and
ladder bands, `presets` lists the ladders, and `verify P` checks that a project's images still match their recorded
SHA-256. `new SCAN.zip --no-overlay` opens a two-channel scan without the merged color gel.

## Use with an AI assistant

### MCP (Mac app)

An assistant such as Claude can work on your projects over MCP. It can read projects, place lane dividers, set labels,
ladders and band names, render previews and export figures. It can't change the image, Keep original pixels or
brightness and contrast. This is off until you turn it on, and the Python version doesn't have it.

There are two ways to connect it. Settings › LLM Access shows both commands with a Copy button.

- **The open app.** Turn on Allow LLM access, then copy the `claude mcp add` command shown there. The assistant works in
  the windows you have open, and every change it makes is one undo step. The server listens on 127.0.0.1 only and needs
  a token, which is kept in your Keychain. GelScribe only opens the Keychain while LLM access is on. After you install a
  new version, macOS may ask once whether GelScribe can use it; click Always Allow.
- **Project files, without the app.** The helper inside the app serves MCP on the project files directly. In Claude
  Code, add it with this command:

  ```bash
  claude mcp add gelscribe -- /Applications/GelScribe.app/Contents/Helpers/gelscribe mcp
  ```

  In Claude Desktop, add this to `claude_desktop_config.json` (Settings › Developer › Edit Config) and restart it:

  ```json
  {
    "mcpServers": {
      "gelscribe": {
        "command": "/Applications/GelScribe.app/Contents/Helpers/gelscribe",
        "args": ["mcp"]
      }
    }
  }
  ```

An organization can block adding MCP servers in Claude Code. If the command is refused, ask whoever manages your
account, or use Claude Desktop.

### Skill (both versions)

`skills/gelscribe` is a skill for Claude Code and Claude Desktop that teaches an assistant to make a figure with the
command-line tool: reading lane and band positions off a pixel ruler (`scripts/ruler.py`, which needs Pillow), placing
lanes, labels, the ladder and band names, and checking the render before exporting. It asks you for the ladder and gel
system rather than guessing. For Claude Code, copy the `gelscribe` folder into `~/.claude/skills/`. For Claude Desktop,
zip the folder and upload it as a skill in its settings.

## Python version

Start it with the launcher in the `python` folder. The first start sets it up.

- **Windows:** double-click `GelScribe.bat`. Setup adds GelScribe to the Start menu and puts a shortcut in the folder;
  start it from either after that.
- **Mac:** double-click `GelScribe.command`. The first time, macOS refuses because the file was downloaded:
  Control-click it and choose Open, or on macOS 15 and later go to System Settings › Privacy & Security and click Open
  Anyway. A Terminal window shows the setup, and you can close it once GelScribe opens. The libraries GelScribe uses
  support macOS 12 and later; on an Apple silicon Mac with macOS 12 or 13, use Python 3.11 or 3.12. So far it has only
  been tried on macOS 27.
- **Linux:** run `./GelScribe.sh`. Setup also adds GelScribe to the applications menu. If Qt can't open a window,
  install `libxcb-cursor0` (`sudo apt install libxcb-cursor0` on Debian or Ubuntu). It hasn't been tried on Linux yet.

### What setup does

Setup never downloads Python. It looks through the Pythons on the computer for one that already has what GelScribe uses:
Qt (PySide6), NumPy, SciPy, Pillow, tifffile, imagecodecs and pikepdf. It checks `python` on the PATH, python.org's
installs, and Anaconda, Miniconda or Miniforge with all their environments, and on a Mac or Linux also Homebrew, pyenv
and uv.

- If one has everything, GelScribe runs from it and nothing is downloaded.
- If not, setup makes a private environment in a `.venv` folder from one of them. It reuses what that Python already has
  and downloads only what's missing, at most about 170 MB. On Windows it then removes the parts of Qt that GelScribe
  doesn't use, which saves about 150 MB of disk.
- If no Python 3.11 or newer can make the environment, setup says so and you install one yourself.

Your own Pythons and conda environments are only read. Setup runs each Python once to see what it has, without writing
anything into it. It never runs conda, and pip installs only into `.venv`, even if your pip settings say otherwise.

Qt's Python bindings support a new Python some months after it comes out. Python 3.11 to 3.14 work now. If all you have
is a newer one, install Python 3.13 next to it from python.org, and setup finds it.

### If it stops opening

Delete `python.txt`, where setup saves its choice, and start GelScribe again with `GelScribe.bat`, `GelScribe.command`
or `GelScribe.sh`. The Start menu shortcut and `GelScribe.lnk` don't run setup. Errors are logged to
`%APPDATA%\GelScribe\GelScribe.log` on Windows and `~/.config/GelScribe/GelScribe.log` on a Mac or Linux.

## Building from source

```
mac/       the Mac app (Swift, SwiftUI and AppKit)
python/    the Python version (Qt), which is also the Windows program
skills/    the skill for Claude
docs/      the tutorials, the example images and the pictures
```

### Mac app

It is built and tested with Xcode 27. It also compiles against the macOS 26.5 SDK, so Xcode 26.5 should work, though
that hasn't been tried. Xcode 16 and older can't build it. The Command Line Tools are enough; you don't need the full
Xcode.

```bash
cd mac
./make-app.sh
```

That makes `mac/GelScribe.app`. The first build downloads [Sparkle](https://sparkle-project.org), the updater, from
GitHub. `swift test` runs the tests; a few need a gel image that isn't in the repository and are skipped.

### Python version

It runs without a build. To run its tests, go to the `python` folder and use the Python that GelScribe runs from. Its
path is in `python.txt`; on Windows that's `pythonw.exe`, so use the `python.exe` next to it.

```bash
python -m pip install pytest
python -m pytest
```

### Windows program and installer

On a Windows PC, double-click `python\build-exe.bat`. The first run downloads python.org's Python 3.13 into
`python\build\python` and takes a few minutes. The build uses only that Python and changes nothing else on the PC.
Anaconda can't be used, because its copies of Windows DLLs clash with Qt's.

The program ends up in `python\dist\GelScribe`, with `GelScribe.exe` and `gelscribe-cli.exe`, and zipped as
`python\dist\GelScribe-Windows.zip`. If [Inno Setup 6](https://jrsoftware.org/isdl.php) (free, 6.3 or newer) is
installed, the script also makes the installer, `python\dist\GelScribe-Setup.exe`.

### Making a release

The update key is made once, on a Mac, with `mac/Tools/make-update-key.sh`. The private half stays in that Mac's
Keychain.

1. Set the version in `mac/make-app.sh` and in `python/gelscribe/__init__.py`, and write what's new in a Markdown file.
2. On the Mac, run `./make-release.sh NOTES.md` in the `mac` folder. It makes `GelScribe.dmg` and `appcast.xml` in
   `Release/<version>`.
3. On the PC, run `python\build-exe.bat` with Inno Setup installed. To try an update before publishing, run
   `try-update.bat /local` in the `python` folder: it installs a GelScribe 0.9.9 and offers it the installer you just
   built. Without `/local`, the 0.9.9 looks for the latest release on GitHub.
4. Copy `GelScribe-Setup.exe` to the Mac with the key and run
   `python3 python/build/windows_feed.py NOTES.md GelScribe-Setup.exe`. It signs the installer and writes
   `appcast-windows.xml`.
5. Publish a GitHub release tagged `v<version>` with all four files: `GelScribe.dmg`, `appcast.xml`,
   `GelScribe-Setup.exe` and `appcast-windows.xml`. The installed copies read the two lists from the latest release, so
   without them no copy finds the update.

## AI use

Parts of the code, in both versions, and parts of this README and the tutorials were written with
[Claude Code](https://claude.com/claude-code). The logo was generated with ChatGPT.

## License

MIT, see [LICENSE](LICENSE). The Mac app includes [Sparkle](https://sparkle-project.org), and the Windows installer
includes [WinSparkle](https://winsparkle.org), both under the MIT license.
