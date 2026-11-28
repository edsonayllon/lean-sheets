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
- **The sheet notices you.** Hovering lights the row and its column letter. The title row slides in once it scrolls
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
- **Peace.** No accounts, no network, no notifications, no badges, no "what's new" screens.
- **Patience and gentleness.** It asks before a real loss, such as when saving a multi-sheet workbook as CSV, and at
  no other time. Messages blame the app, never the person.
- **Self-control.** No dependencies beyond the system's zlib. The whole app is under 1 MB.

## Light

> "The lamp of the body is the eye. If therefore your eye is sound, your whole body will be full of light."
> (Matthew 6:22)

A sound eye is a single, clear one. Light means the person sees their data plainly, with one thing in focus at a
time, and the app itself is light to carry.

- **One focus.** The grid is the dominant element, and toolbar, headers and bars recede into secondary colours.
  The accent colour (the system's own) is spent only on selection and on the cell being edited.
- **What you see is what's in the file.** CSV text shows exactly as written. Numbers are right-aligned in tabular
  digits so columns of figures line up. Errors are red. Spreadsheet number formats from .xlsx files ($1,200.00,
  15%, 2026-11-27) are shown as Excel would show them.
- **Glass where light can pass.** The controls that float above the sheet (the toolbar, and the bar of sheet tabs
  and live figures) sit on Apple's Liquid Glass, so the data shows through them and the sheet runs to the
  window's edge. On macOS before 26 they use the system's translucent material. Cells and headers are never glass,
  because figures need a solid ground to read crisply.
- **Nothing hidden in the dark.** It's open source, uses plain open formats, and has no telemetry.
- **Light to carry.** About 1 MB on disk, where the app it replaces took hundreds.
- **At home in light and dark.** Every colour is a system colour, so it follows the Mac's appearance.

## The visual vocabulary

This vocabulary keeps the four principles consistent everywhere (Balance, Rhythm, Unity, Contrast, Emphasis).
It's defined in `Sources/LeanSheets/Theme.swift`.

- **Spacing** in multiples of 4 pt: 24 pt rows and headers, 8 pt cell padding, a 32 pt bottom bar.
- **Type:** the system font with monospaced digits. Cells are 13 pt, headers 11 pt medium, and the title row is
  semibold.
- **Colour roles:** canvas, chrome, grid line, text, secondary text, error, and one accent.
- **Motion:** three durations, all easing out.
- **Surfaces:** solid for content, glass for floating controls.

## The icon

The icon (drawn by `scripts/make-icon.swift`) carries Full and Alive first, because they're what a person should
feel before they open the app.

- **Full:** a sheet with something in every cell, warm as bread under a crust-coloured title row. Living water
  fills it from below, and the figures stay visible through the water, so nothing is lost.
- **Alive:** the water's surface is a wave rolling across the sheet, with a fainter wave a beat behind it. The one
  live cell, in the accent blue, is lifted on the crest.
- **Light:** one focus (the live cell), and only two colours besides the sheet: crust and water.

## Checking a change against the principles

Before merging a change to how the app looks or behaves, ask:

1. **Full:** does any data, formatting or file detail get lost, cut off or left out?
2. **Alive:** does the screen answer the person's action at once, and can they see that it did?
3. **Abiding:** does it still behave like every other Mac document, and save to the same file in the same format?
4. **Light:** is there one obvious focus? Did it add weight (size, dependencies, chrome) that the job doesn't need?
