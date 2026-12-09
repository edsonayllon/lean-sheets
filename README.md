# Lean Sheets

A small, fast app for Mac and Windows for opening and editing CSV and Excel files. The whole Mac app is under 3 MB, with a server for AI agents inside it and an assistant you can ask in the window. It saves your file
in the format it came in, and it leaves everything it didn't edit exactly as it was.

It's made for people who only open a spreadsheet app to look at or fix a CSV or an .xlsx, and would rather not
keep hundreds of megabytes of office software around for that.

## What it does

- **Opens** `.csv`, `.tsv` and `.xlsx`. Double-click a file, drag it onto the icon, or use File › Open.
  OpenDocument (`.ods`) and old Excel (`.xls`) files open too, as a copy converted to an Excel workbook (see
  below).
- **Edits** like a spreadsheet: type to replace a cell, double-click or press F2 to edit one, Return and Tab to move,
  arrow keys, shift-click and drag to select, and Cut, Copy and Paste with other apps (tab-separated).
- **Calculates** formulas as you type: `=SUM(B2:B40)`, `=VLOOKUP(...)`, `=IF(...)`, `=SUMIFS(...)` and about 165
  more (see below). The bottom bar shows the sum, average, minimum and maximum of whatever is selected.
- **Rows and columns:** insert or delete rows and columns, with formulas updating to match. Sort by any column (a
  title row stays on top), fill down (⌘D) and right (⌘R), and drag a column edge to resize it (double-click the edge
  to fit). Zoom with ⌘+ and ⌘−.
- **Fonts:** in a workbook, set a cell's font and size (⌘T), or make it bold (⌘B), italic (⌘I), underlined (⌘U) or
  struck through (⇧⌘X). A CSV can't hold fonts, so you're offered a workbook to keep them.
- **Finds** as you type (⌘F), with Find Next (⌘G) and Find and Replace (⌥⌘F).
- **Workbooks:** every sheet of an .xlsx gets a tab along the bottom.
- **Saves** to the same file and format (⌘S), or Save As (⇧⌘S) to another one. Undo covers everything, unsaved work
  is kept safe if the app or the Mac crashes, and you're asked before anything would be lost.

### Your file stays your file

- **CSV and TSV.** The delimiter (comma, semicolon, tab, pipe), quoting style, text encoding (UTF-8 with or without
  a byte-order mark, UTF-16, Windows-1252) and line endings are detected and kept. Cells are text, so `007` and
  `02134` keep their leading zeros. A file opened and saved without edits comes back byte for byte.
- **Excel (.xlsx).** Saving rewrites only the cells you changed. Styles, number formats, column widths, merged
  cells, charts, images, comments, other sheets and defined names are carried through untouched. An edited cell
  keeps its number format, so `$1,200.00` stays currency. Typing `2026-11-27` or `15%` stores a real date or
  percentage, as Excel would.

### Files it converts

An `.ods` (what LibreOffice saves) or an `.xls` (what Excel saved before 2007) opens as a new workbook holding
what was read from it. Save asks where to put the `.xlsx`; the original is never written to, and a message says
so when the file opens.

- **`.ods`:** values and formulas come across.
- **`.xls`:** values come across, and each formula's last result in place of the formula.
- Formatting and charts don't come across from either, and a date's time of day is dropped. A password-protected
  workbook, or one saved by Excel 95 or earlier, can't be read.

## Install

Download `LeanSheets-<version>.zip` from [Releases](../../releases), unzip it and move **Lean Sheets** to
Applications. The release build isn't notarized yet, so the first time you open it, right-click the app, choose
**Open**, and confirm.

To build it yourself you need macOS 13 or later and Xcode. Build with Xcode 26 or later to get the Liquid Glass bar; older Xcode builds use the translucent material instead.

```sh
./scripts/build-app.sh            # builds build/Lean Sheets.app
./scripts/build-app.sh --install  # and copies it to /Applications
```

To make it the app that opens CSV and Excel files when you double-click them, choose **Lean Sheets › Open CSV and
Excel Files with Lean Sheets**.

### Windows

Lean Sheets for Windows does the same things with the same engine, so a file it saves is the file the Mac app
would save. Download `LeanSheets-<version>-windows-x64.zip` (or `-ARM64` for a Windows on Arm PC) from
[Releases](../../releases), unzip it anywhere and run **LeanSheets.exe**; nothing needs installing. The zip isn't
signed yet, so the first time Windows SmartScreen may ask: choose **More info › Run anyway**. Opening a file
while it's running opens it in the same app. Help › Open CSV and Excel Files with Lean Sheets lists it, for your
account only, in Open with and in Settings › Default apps, and opens that page, where Windows asks you to choose
it (the Store's copy is listed there from the start).

It's far bigger than the Mac's 3 MB (about 240 MB unzipped before .NET trimming was turned on; not yet measured
since): it carries its own .NET, Windows App SDK and Swift
runtimes (the Swift one with its Unicode tables), where the Mac app uses what macOS has built in. The copy from the Microsoft Store has the assistant; the zip, like a copy built yourself, uses the MCP server
for AI instead.

The shortcuts are Windows' own: Ctrl where the Mac has ⌘, and

| Mac | Windows | |
| --- | --- | --- |
| ⌘G, ⇧⌘G | F3, Shift+F3 | Find Next, Find Previous |
| ⌥⌘F | Ctrl+H | Find and Replace |
| ⇧⌘Z | Ctrl+Y | Redo |
| ⇧⌘X | Ctrl+5 | Strikethrough |
| ⌘T | Ctrl+Shift+F | Font |
| ⇧⌘A | Ctrl+Shift+A | Assistant |
| Return in a cell, ⌥Return | Enter, Alt+Enter | Commit, a new line in the cell |

## Formulas

Operators: `+ - * / ^ & % = <> < > <= >=`. References: `A1`, `$A$1`, ranges like `A1:C9`, whole columns like `A:A`,
and other sheets with `Sheet2!B3` or `'My Sheet'!B3`.

| Kind        | Functions |
| ----------- | --------- |
| Math        | SUM, PRODUCT, SUMPRODUCT, SUMSQ, ABS, ROUND, ROUNDUP, ROUNDDOWN, INT, TRUNC, MOD, QUOTIENT, SQRT, POWER, EXP, LN, LOG, LOG10, PI, SIGN, CEILING, FLOOR, MROUND, EVEN, ODD, GCD, LCM, FACT, COMBIN, RAND, RANDBETWEEN, SIN, COS, TAN, ASIN, ACOS, ATAN, ATAN2, RADIANS, DEGREES |
| Statistics  | AVERAGE, MIN, MAX, MEDIAN, MODE, STDEV(.S/.P), VAR(.S/.P), COUNT, COUNTA, COUNTBLANK, SUBTOTAL, AVERAGEA, MAXA, MINA, LARGE, SMALL, RANK, PERCENTILE, QUARTILE, GEOMEAN, CORREL, SLOPE, INTERCEPT |
| Conditional | IF, IFS, IFERROR, IFNA, AND, OR, XOR, NOT, SWITCH, CHOOSE, SUMIF, SUMIFS, COUNTIF, COUNTIFS, AVERAGEIF, AVERAGEIFS, MAXIFS, MINIFS |
| Lookup      | VLOOKUP, HLOOKUP, XLOOKUP, INDEX, MATCH, XMATCH, LOOKUP, INDIRECT, OFFSET, ROW, COLUMN, ROWS, COLUMNS |
| Text        | LEN, LEFT, RIGHT, MID, UPPER, LOWER, PROPER, TRIM, CLEAN, CONCAT, CONCATENATE, TEXTJOIN, SUBSTITUTE, REPLACE, FIND, SEARCH, TEXTBEFORE, TEXTAFTER, REPT, EXACT, VALUE, NUMBERVALUE, TEXT, FIXED, CHAR, CODE, T, N |
| Dates       | TODAY, NOW, DATE, TIME, DATEVALUE, YEAR, MONTH, DAY, WEEKDAY, WEEKNUM, ISOWEEKNUM, HOUR, MINUTE, SECOND, DAYS, DAYS360, YEARFRAC, DATEDIF, EDATE, EOMONTH, NETWORKDAYS, WORKDAY |
| Money       | PMT, FV, PV, NPER, RATE, NPV, IRR |
| Lists       | UNIQUE, FILTER, SORT, TRANSPOSE, SEQUENCE, TEXTSPLIT |
| Information | ISBLANK, ISNUMBER, ISTEXT, ISNONTEXT, ISLOGICAL, ISERROR, ISNA, ISEVEN, ISODD, NA |

A formula from an .xlsx that uses a function not on this list shows the result Excel last saved, and Excel
recalculates it when the file is next opened there.

### Formulas that fill several cells

A formula made with one of the Lists functions fills the cells below and beside it with its result:
`=UNIQUE(A2:A40)` typed in one cell lists each different value down the column. The cells it fills hold nothing
themselves, so the list grows and shrinks as the data changes. If something is in the way, the formula shows
`#SPILL!` until it's cleared. Inside another function the result is just that function's argument, as in
`=SUM(UNIQUE(A2:A40))`.

It's saved the way Excel marks such a formula (taken from how the XlsxWriter library writes one; it hasn't been
opened in Excel yet), and it's still one when the file is opened here again. An empty cell in a result shows 0.
Copied together with its formula, a result is pasted as the formula alone, which fills its own cells where it
lands. A reference to a whole result (`D1#`) isn't understood: name the range (`D1:D9`).

Array formulas from an .xlsx (`{=SUM(A1:A3*B1:B3)}`, and ones that spill) are worked out too when Lean Sheets
gets the result the file has. One it would work out differently keeps the file's result, and so do all of them in
a workbook with so many that working them out would hold up opening it. A copy of an array formula (Copy and
Paste, Fill Down, Cut and Paste) is an array formula too.

A formula that spills in a file from Excel becomes one that grows and shrinks here only if Lean Sheets would
write it back exactly as the file has it, so that a file nobody edits still comes back unchanged. Any other
keeps the range the file gave it, like the array formulas below.

An array formula that fills a fixed range is changed whole or not at all, as in Excel. You can clear, cut, paste
over or delete all of its cells, and edit the formula in its first cell. Typing in one of the other cells,
clearing or pasting over some of them, inserting or deleting rows or columns through the range and sorting its
rows apart are refused, with a message that says which cells the formula fills.

## The assistant

View › Show Assistant (⇧⌘A), or the sparkle in the toolbar, opens a panel beside the sheet. Ask about the
spreadsheet or say what to change: "Harbor Cafe's first order was 8 bags, not 6. Fix it and tell me what changed."
The panel shows your question, each thing the assistant did to the sheet (`read_range A1:F19`, `write_cells D2 = 8`)
and its answer, and the cells that now show something else stay lit in the sheet.

- **It works on the open spreadsheet**, with the same seven tools an agent gets below, so only the cells it writes
  change. Nothing is saved: its changes wait for you to save, like your own.
- **One Undo takes back everything one answer changed.** If you type in the sheet while it's working, your edit
  keeps its own place in the undo list.
- **Nothing leaves your Mac until you agree, once.** Then a question sends your words and the cells the assistant
  reads to answer it to Lean Sheets' server, and on to Claude, the model from Anthropic that writes the answer.
  The server keeps a count of your questions and nothing else: no question, cell or answer is stored or logged.
  Without the assistant the app makes no network connection at all.
- **It comes with the copy from the Mac App Store**, with some free questions; more are sold there in packs, which
  don't expire. There's no account: questions are counted against the App Store's record of your download. A
  question that fails before the assistant has done anything isn't counted, and one that's stopped partway (a lost
  connection, or none left) is kept and carried on when you try again without being counted twice.
- A copy you build yourself, or download from here, has the panel but can't ask: it has no App Store record. Use
  your own AI through the MCP server instead.

The server is in the website's repository (`lean-sheets-website/functions`), which documents what the app sends.

## For AI agents

An agent pointed at a spreadsheet in a browser works by screenshot: find the cell, click, type, look again.
`lean-sheets-mcp` gives it the file directly instead, through the [Model Context Protocol](https://modelcontextprotocol.io).
It's a program of its own, separate from the app, built on the same engine, so an agent's edit keeps the same
promise as yours: only the cells it wrote change.

| Tool                | What the agent gets |
| ------------------- | ------------------- |
| `describe_workbook` | The sheets, each one's size and its first row. |
| `read_range`        | A range as a grid, each cell as the spreadsheet shows it, then the formulas in it. At most 200 rows and 50 columns a call. |
| `find`              | The cells whose text contains a query, in one sheet or all of them. |
| `write_cells`       | Sets cells as if typed in (a value starting with `=` is a formula), saves the file in its own format, and lists what changed and what the formulas that depend on it now show. |
| `insert`            | Inserts empty rows above a row, or columns to the left of a column. Formulas follow the cells they refer to. |
| `delete`            | Deletes whole rows or columns. Formulas are updated. |
| `sort`              | Sorts rows by one column. A title row stays on top, and by default only the block of data down to the first empty row is sorted, so totals kept below a gap stay put. |

Every tool that changes a file takes `dry_run`, which shows the result without saving. `.ods` and `.xls` files
can be described, read and searched, but not changed: they're read by converting them.

It comes inside the app you download here (the Mac App Store's copy can't carry it: a sandboxed tool started by
another program can't open files by path). Tell your agent where it is; for Claude Code:

```sh
claude mcp add lean-sheets -- "/Applications/Lean Sheets.app/Contents/MacOS/lean-sheets-mcp"
```

Or build it on its own with `swift build -c release --product lean-sheets-mcp`.

On Windows it's `lean-sheets-mcp.exe`, beside `LeanSheets.exe` in the zip (and the Swift runtime DLLs it needs):

```sh
claude mcp add lean-sheets -- "C:\Users\you\Apps\LeanSheets\lean-sheets-mcp.exe"
```

It talks over stdin and stdout and uses no network. It's written to answer clients that open with a handshake
(protocol versions up to 2025-11-25) and ones that don't (2026-07-28), and its tests hold it to those messages.
It has been run with Claude Code as the client. Each call opens the file, does one thing and closes it. A
change is saved straight away. If the same file is open in Lean Sheets, the window shows the change as it lands
and the cells that changed flash; with unsaved changes of your own there, save first, since those are never
replaced. Sheets can't be added, renamed or removed through it.

## What it doesn't do (yet)

- Colours and borders aren't shown or edited, though they're kept in the file. Merged cells show as separate
  cells, and charts and images are kept but not shown.
- Old-style array formulas (the ones Excel shows in braces) can't be typed in. Lean Sheets works a copy of one out itself, even where the original keeps
  the file's result, so a copy can show something else than Excel will (#NAME? for a function Lean Sheets doesn't
  have) until Excel opens the file and recalculates it. Pasted into a CSV, a copy is an ordinary formula.
- Where a formula fills several cells, the cells after the first show their result in the formula bar, not the
  formula. A formula that spills in a file from Excel, where Lean Sheets wouldn't write it back the same way,
  keeps the range the file gave it: it isn't grown or shrunk, and typing in that range is refused where Excel
  would show #SPILL!.
- An array formula Lean Sheets can't work out (one with SORTBY or LET, say) that's cut and pasted into another
  workbook shows #NAME? there until Excel opens the file. Within one workbook it keeps the results it showed.
- Sheets can't be added, renamed or removed.
- Inserting or deleting rows and columns updates formulas, merged cells, selections and conditional formatting
  ranges. It doesn't update defined names or chart ranges.
- Apple Numbers `.numbers` files can't be opened. Export them to .xlsx or CSV first. An `.xls` loses its
  formulas when it's converted, keeping their results.
- Saving a multi-sheet workbook as CSV saves only the sheet on screen (you're asked first).

## Design

The app follows four principles, **Full, Alive, Abiding and Light**, described in [DESIGN.md](DESIGN.md).

## Development

```
Sources/SheetCore    the CSV, XLSX, ZIP and formula engine (no AppKit; builds and tests on Linux)
Sources/CZlib        the system zlib, for reading and writing the zip inside an .xlsx
Sources/LeanSheets   the Mac app (AppKit), with the assistant's panel, its purchases and its connection
Sources/SheetAgent   the tools an AI gets, the MCP server that offers them to an agent, and the assistant's
                     conversation with its server (no AppKit; tested on Linux)
Sources/lean-sheets-mcp  that server as a program, over stdin and stdout
Tests/SheetCoreTests round-trip, formula and format tests, using only synthetic files
Tests/SheetAgentTests the agent's tools on real files, the MCP messages around them, and the assistant's
                     conversation against a stand-in server
Tests/LeanSheetsTests the app driven as a person drives it: type, cut, paste, undo, ask (Mac only)
scripts/             building the app bundle and drawing its icon
Sources/SheetBridge  the engine for other languages: documents with their undo, and JSON requests, behind a C
                     interface (LeanSheetsCore.dll on Windows)
Sources/CZlibWindows zlib's own sources, built only on Windows, which has no system zlib
windows/             the Windows app (C#, WinUI 3, Win2D) over LeanSheetsCore.dll, its engine tests, build.ps1
```

### Windows

On a Windows PC with Swift 6.2, the .NET 10 SDK and the Visual Studio C++ build tools:

```powershell
swift test                                  # the engine, tools and bridge, as on Linux
.\windows\build.ps1 -SelfTest                # build\windows\<platform>: the engine, the Swift runtime, the app
dotnet test windows\LeanSheets.Engine.Tests   # the C# side, with LEANSHEETS_CORE_DIR set to .build\debug
```

`build.ps1 -Msix -Version 1.2.3` also makes the Microsoft Store package in `build\windows\msix`; put the
identity Partner Center gives the app into `windows\LeanSheets\Package.appxmanifest` first. The app's UI is
written in C# with no XAML pages, so on a Mac `dotnet build windows/LeanSheets -p:Platform=x64 -r win-x64` type-checks it (the
steps that need Windows' own tools are skipped there), and the C# engine tests run against
`.build/debug/libLeanSheetsCore.dylib`. The **Windows** workflow, run by hand, builds and tests all of it on x64
and ARM64 and starts the app once; **Build Windows app** attaches a release's zips.

`./scripts/build-app.sh` builds the app you download. `./scripts/build-app.sh --app-store` builds the Mac App
Store's copy into `build/app-store/`: sandboxed (`Resources/AppStore.entitlements`) and without the MCP server.

To try the assistant without the App Store, run the server on the Firebase emulators, where a made-up install
stands in, and point the app at it with consent given on the command line:

```sh
(cd ../lean-sheets-website && npm --prefix functions run build \
  && firebase emulators:start --only functions,firestore --project demo-lean-sheets)
open -a "build/Lean Sheets.app" Orders.xlsx --args \
  -AssistantAPI http://127.0.0.1:5001/demo-lean-sheets/us-central1/api/api/v1 -AssistantConsent YES \
  -AssistantAsk "What's the total for Harbor Cafe?"    # optional: asks as soon as the window is up
```

The emulated server needs a Claude credential of your own to answer (`ANTHROPIC_API_KEY` in the shell that starts
it); without one every question ends in "Something went wrong on the assistant's side", which still shows the
app and the server agree on everything up to the model.

Run the tests with `swift test`. On a Mac that runs the app's tests as well as the engine's. They open each
document in a window that's never shown and give it a pasteboard of its own, so nothing appears on screen and what
you've copied is left alone. Set `LEAN_SHEETS_EXPORT_DIR=/some/folder` to also write sample workbooks there for
checking in Excel or another reader.

Commits follow [Conventional Commits](https://www.conventionalcommits.org) (`feat:`, `fix:`, ...). Pull requests run
the engine's tests on Linux; the app's tests need a Mac, so run them before a release. Merging into the `release` branch tags a version and writes release notes with
[semantic-release](https://semantic-release.gitbook.io). The Release workflow then builds the Mac
and Windows apps for the new version and attaches them. No workflow runs on main.

## License

[MIT](LICENSE)
