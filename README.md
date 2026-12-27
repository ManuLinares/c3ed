<a href="https://c3-lang.org">
  <img src="https://c3-lang.org/assets/logo.svg" align="right" height="100" />
</a>

### c3ed

text editor and micro-IDE for C3

<p align="center">
  <img src="docs/preview.gif" alt="c3ed preview" width="800">
</p>

## Press `F1` for the shortcuts.

<details>
<summary>Features</summary>

**Tour**

<img src="docs/tour.gif" alt="Tour" width="800">

**Write and run**

<img src="docs/run.gif" alt="Write and run" width="800">

**Navigate and rename**

<img src="docs/navigate.gif" alt="Navigate and rename" width="800">

**Edit**

<img src="docs/edit.gif" alt="Edit" width="800">

</details>

## Build

```bash
git clone --recursive https://github.com/ManuLinares/c3ed && cd c3ed

c3c build linux
# c3c build windows
# c3c build macos

# Open specific file or project folder
build/c3ed src/myfile.c3

# Keep the terminal until c3ed is closed, as git needs
git config core.editor "c3ed --wait"
```

C3 completion, diagnostics, hover, signatures and navigation come from [c3ls](https://github.com/c3lang/c3ls), built into c3ed. It needs `c3c` in the `PATH`. To update it:

```bash
git submodule update --remote deps/c3ls
```

<details>
<summary>File overview</summary>

```text
src/
- main.c3               // App entry point, window lifecycle, event polling loop
- config.c3             // Theme, colors, editor settings
- text/
  - piecetable.c3       // Piece table data structure, undo stack, fast search
  - document.c3         // Document model, cursors, Tab viewport, text actions
  - syntax.c3           // Colors for the tokens of the c3ls lexer
  - snippet.c3          // Completion snippets and their placeholders
- editor/
  - editor.c3           // Editor coordinator, commands, keybindings, session persistence
  - modal.c3            // ModalState, Find/Replace, Fuzzy file picker, Grep, Symbol outline
  - navigation.c3       // Going back and forward
  - backup.c3           // Copies of unsaved text, restored after a crash
  - workspace.c3        // Workspace, git marks, changes on disk
- panel/
  - panel.c3            // Bottom panel: tabs, clicks, drawing
  - terminal.c3         // Output of programs and the links in it
  - list.c3             // Rows of the problems and references
- lsp/
  - client.c3           // Talks to c3ls
  - server.c3           // Runs c3ls (`c3ed --lsp`)
  - assist.c3           // Suggestions, signatures, hover, go to definition
  - references.c3       // References and renaming
  - markdown.c3         // Markdown for the hover popup
- ui/
  - render.c3           // Layout metrics, UI widgets, read-only render pipeline
  - font.c3             // Font loading (stb_truetype), fallback font chain, glyph drawing
  - platform.c3         // Window, input, clipboard (std::gfx)
  - platform_draw.c3    // Shapes and glyph atlas (OpenGL)
```

</details>
