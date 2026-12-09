# Design principles

Lean Sheets is built on four principles, taken from what Jesus said about the bread of life, living water, the
vine and the lamp of the body. Each one names something the app should be for the person using it, and each is
checked against the real app, not just the plan. Quotes are from the World English Bible.

| Principle   | Source                                  | The person feels                            |
| ----------- | --------------------------------------- | ------------------------------------------- |
| **Full**    | the bread of life (John 6)              | nothing is missing and nothing is lost      |
| **Alive**   | living water (John 4 and 7)             | the sheet answers them as they work         |
| **Abiding** | the vine and the Spirit (John 15, Gal 5) | it stays with their file, steady and calm   |
| **Light**   | the lamp of the body (Matthew 6)        | they see clearly, and the app weighs little |

## Full

> "I am the bread of life. Whoever comes to me will not be hungry, and whoever believes in me will never be
> thirsty." (John 6:35)

> "When they were filled, he said to his disciples, 'Gather up the broken pieces which are left over, that
> nothing be lost.'" (John 6:12)

Bread fills, and after the five thousand ate, the leftovers were gathered so nothing was lost. Full means the
person has what they came for, and the app never drops what they gave it.

- **Nothing lost.** An .xlsx is saved by changing only the cells that were edited. Every other part of the file,
  including styles, charts, comments, other sheets and defined names, is written back byte for byte. A CSV keeps
  its delimiter, quoting, encoding, line endings and blank fields, so opening and saving one without edits gives
  back the identical file. "007" stays "007". The tests in `Tests/SheetCoreTests` hold the app to this.
- **The window is full of the sheet.** The grid runs edge to edge with no margins or panels. It always reaches past
  the data, so there's room to keep typing in any direction.
- **Columns open fitted to their content,** so nothing is cut off when a file first appears.
- **Complete for the job.** Formulas with live results, sort, find and replace, fill down and right, insert and
  delete rows and columns, multiple sheets, copy and paste with other apps, undo for everything.
- **Full of their data, not of features.** Nothing is added that the job of editing CSV and Excel files doesn't
  need.

## Alive

> "Whoever drinks of the water that I will give him will never thirst again; but the water that I will give him
> will become in him a well of water springing up to eternal life." (John 4:14)

> "He who believes in me, as the Scripture has said, from within him will flow rivers of living water." But he
> said this about the Spirit. (John 7:38-39)

Living water is moving water. Alive means the sheet responds the moment someone acts, and they can feel it respond.

- **Motion follows the hand.** The selection glides between nearby cells instead of jumping. A cell that changes
  glows briefly and fades. The sheet tab's highlight slides to the chosen sheet.
- **Everything is live.** Formulas recalculate as soon as a cell changes. Select cells and their sum, average,
  minimum and maximum appear in the bottom bar. Matches light up while a search is still being typed.
- **The sheet notices you.** Hovering lights the row and its column letter. A toolbar button or a sheet tab shows
  a soft plate under the pointer, and a deeper one while its menu is open. The title row slides in once it scrolls
  off the top. The editor grows as you type a long entry.
- **Motion never delays input.** There are three speeds (0.12 s to follow the hand, 0.24 s for things appearing,
  0.7 s for an afterglow), and typing never waits for an animation.

## Abiding

> "Remain in me, and I in you. As the branch can't bear fruit by itself unless it remains in the vine, so neither
> can you, unless you remain in me. I am the vine. You are the branches. He who remains in me and I in him bears
> much fruit, for apart from me you can do nothing." (John 15:4-5)

> "But the fruit of the Spirit is love, joy, peace, patience, kindness, goodness, faithfulness, gentleness, and
> self-control." (Galatians 5:22-23)

> "If we live by the Spirit, let's also walk by the Spirit." (Galatians 5:25)

The branch bears fruit because it stays joined to the vine, and the life that flows (Alive) comes from that
abiding. For the app, abiding means staying joined to the person's own file and behaving the same way every time.
The fruit of the Spirit describes how it behaves.

- **It stays in the file.** A CSV opens as a CSV and saves as a CSV. An .xlsx opens and saves as an .xlsx. There is
  no import step, no conversion into a private format, and no export dance. Changing formats is a deliberate Save As.
- **Faithfulness.** It's a real Mac document app: Undo and Redo for every change, the edited dot, Save As with a
  format menu, Open Recent, and crash recovery. Shortcuts are the ones people already know.
- **Peace.** No accounts, no notifications, no badges, no "what's new" screens. No network either, unless you
  ask the assistant something, and it asks first.
- **Patience and gentleness.** It asks before a real loss, such as when saving a multi-sheet workbook as CSV, and at
  no other time. Messages blame the app, never the person.
- **Self-control.** No dependencies beyond the system's zlib. The whole app is under 3 MB. Windows has no system
  zlib, so the Windows build compiles zlib's own sources (`Sources/CZlibWindows`, unchanged from zlib 1.3.1).

## Light

> "The lamp of the body is the eye. If therefore your eye is sound, your whole body will be full of light."
> (Matthew 6:22)

A sound eye is a single, clear one. Light means the person sees their data plainly, with one thing in focus at a
time, and the app itself is light to carry.

- **One focus.** The grid is the dominant element, and toolbar, headers and bars recede into secondary colours.
  The accent colour (the system's own) is spent only on selection, on the cell being edited, on cells that just
  changed and on the question you put to the assistant.
- **What you see is what's in the file.** CSV text shows exactly as written. Numbers are right-aligned in tabular
  digits so columns of figures line up. Errors are red. Spreadsheet number formats from .xlsx files ($1,200.00,
  15%, 2026-11-27) are shown as Excel would show them.
- **Glass where light can pass.** The controls that float above the sheet (the toolbar, and the bar of sheet tabs
  and live figures) sit on Apple's Liquid Glass, so the sheet runs under them to the window's edge. On macOS
  before 26 they use the system's translucent material. The glass along the top fades back to solid as it rises:
  clear just above the cells, where the data slides under it, and the window's own colour at the top edge, so the
  title rests on steady ground. Cells and headers are never glass, because figures need a solid ground to read
  crisply.
- **Nothing hidden in the dark.** It's open source, uses plain open formats, and has no telemetry.
- **Light to carry.** Under 3 MB on disk, where the app it replaces took hundreds.
- **At home in light and dark.** Every colour is a system colour, so it follows the Mac's appearance.

## The assistant: new wine, new wineskins

> "No one puts new wine into old wineskins; or else the new wine will burst the skins, and the wine pours out,
> and the skins will be destroyed; but they put new wine into fresh wineskins." (Mark 2:22)

> "No man having drunk old wine immediately desires new, for he says, 'The old is better.'" (Luke 5:39)

The assistant is new wine, and it's given skins of its own instead of being poured into what was already there.

- **Its own tools.** An agent's tools open a file and save it. The assistant's have the same names and work on
  the spreadsheet that's open, through the document's undo, so one Undo takes back everything one answer changed.
- **Its own place.** A panel beside the sheet that isn't there until it's called. It isn't in the formula bar,
  it never speaks first, and nothing is sold outside it.
- **Its own price.** The spreadsheet stands on its own. Questions are counted and bought apart from it, never
  expire, and a question that fails before it starts isn't counted.
- **Its own build.** The Mac App Store's copy is sandboxed and carries the assistant; the copy downloaded here
  carries the MCP server. Each does what its skin can hold.
- **The old is still good.** Someone who only wants a spreadsheet never meets the assistant, and the app makes no
  connection to anything until they ask it a question and agree, once, to what is sent.

The four principles hold inside the panel too. **Full:** every cell an answer changed stays lit, the ones that
recalculated with the ones that were written. **Alive:** each step shows as it happens. **Abiding:** nothing is
saved for you, and Undo works as it always does. **Light:** your question is the one accent, and the answer is
plain text.

## The visual vocabulary

This vocabulary keeps the four principles consistent everywhere (Balance, Rhythm, Unity, Contrast, Emphasis).
It's defined in `Sources/LeanSheets/Theme.swift`.

- **Spacing** in multiples of 4 pt: 24 pt rows and headers, 8 pt cell padding, a 32 pt bottom bar.
- **Type:** the system font with monospaced digits. Cells are 13 pt, headers 11 pt medium, and the title row is
  semibold. The bars are 12 pt, and weight sets the rank there: regular for figures, medium for sheet tabs,
  semibold for the cell reference.
- **Colour roles:** canvas, chrome, grid line, header rule, text, secondary text, error, and one accent.
- **Two rules.** The lines between cells are the faintest thing on the sheet, so the data is read before the grid.
  The rule where the headers and the pinned title row end is about twice as strong.
- **The accent at three strengths:** a soft wash on what's selected (cells and their headers alike), a stronger
  one for a whole row or column, the chosen sheet tab and a cell that just changed, and a line around the range.
- **Figures before labels.** In the bottom bar the numbers are in the text colour and their labels (Sum, Average)
  in the secondary one.
- **Motion:** three durations, all easing out.
- **Surfaces:** solid for content, glass for floating controls. The floating controls share one shape, a 32 pt
  capsule: the table tools, the Find field and the bottom bar. A plate inside one sits 4 pt in, so its ends are
  concentric with the capsule's.

## The icon

The icon (drawn by `scripts/make-icon.swift`) is one bold glyph with room around it, so it reads at any size: nine
spreadsheet cells on a warm tile, with a narrow row-number column and two wide columns.

- **It says what the app is.** Wide cells and a row-number column are a spreadsheet, and the blue cells (the left
  column and the bottom row) make an L, for Lean.
- **Full:** every cell is filled. The four cells the L holds are the colour of bread.
- **Alive:** the L is the colour of living water.
- **Light:** two colours on a quiet ground, and nothing else.

## On Windows

The Windows app (`windows/`) is the same app in Windows' own idiom, on the same engine, so the principles hold
the same way and are checked the same way.

- **Full** is the engine's, so it can't differ: the Windows app saves through the code the Mac app saves through,
  and the bridge (`Sources/SheetBridge`) keeps the Mac's undo rules. Unsaved work is never replaced by a reload,
  and a draft is kept against a crash.
- **Alive:** the same motion at the same three speeds: the selection glides, a changed cell glows and fades, the
  sheet tab's highlight slides, the hovered row and column light.
- **Abiding:** a Windows document app as people know one. Ctrl shortcuts and Windows' own (F3, Ctrl+H, Ctrl+Y),
  the name with a `*` while edited as Notepad shows it, "Do you want to save changes?" with Save, Don't Save and
  Cancel, Save As with a type list, Open Recent, and the system's light or dark mode.
- **Light:** Mica behind the window, Windows 11's counterpart of the Mac's glass, the title bar holding the
  file's name, Find and the assistant, and the sheet edge to edge below. It weighs more than the Mac app,
  since it carries the Swift runtime that macOS has built in, and nothing beyond that: no installer is needed.

## Checking a change against the principles

Before merging a change to how the app looks or behaves, ask:

1. **Full:** does any data, formatting or file detail get lost, cut off or left out?
2. **Alive:** does the screen answer the person's action at once, and can they see that it did?
3. **Abiding:** does it still behave like every other Mac (or Windows) document, and save to the same file in the same format?
4. **Light:** is there one obvious focus? Did it add weight (size, dependencies, chrome) that the job doesn't need?
