# c3ed

text editor and micro-IDE for C3

```bash
git clone --recursive https://github.com/ManuLinares/c3ed && cd c3ed

c3c build linux
# c3c build windows
# c3c build macos

# Open specific file or project folder
build/c3ed src/myfile.c3
```

C3 completion, diagnostics, hover, signatures and navigation come from [c3ls](https://github.com/c3lang/c3ls), built into c3ed. It needs `c3c` in the `PATH`. To update it:

```bash
git submodule update --remote deps/c3ls
```

---

## Shortcuts

### Navigation & Cursors
|  |  |
| :--- | :--- |
| `Arrows`, `Home`, `End` | Move cursor |
| `Ctrl + Left` / `Right` | Word jump |
| `PageUp` / `PageDown` | Page jump |
| `Ctrl + Home` / `End` | Top / bottom of file |
| `Shift + Navigation` | Extend selection |
| `Ctrl + Shift + Home` / `End` | Select to top / bottom |
| `Ctrl + A` | Select all |
| `Ctrl + Shift + Up` / `Down` | Multi-cursor column |
| `Ctrl + D` | Select next occurrence |
| `Ctrl + B` or `Ctrl + Shift + \` | Jump matching bracket `()`, `[]`, `{}` |
| `Ctrl + G` | Go to line |

### Editing
|  |  |
| :--- | :--- |
| `Tab` / `Shift + Tab` | Indent / outdent |
| `Tab` | Accept suggestion, next placeholder |
| `Ctrl + /` or `Ctrl + M` | Toggle comment `//` |
| `Ctrl + Shift + I` | Format file or selection |
| `Ctrl + Shift + D` | Duplicate line |
| `Ctrl + Shift + K` | Delete line |
| `Alt + Up` / `Down` | Move line up / down |
| `Ctrl + Backspace` / `Del` | Delete word left / right |
| `Ctrl + Shift + U` / `Ctrl + U` | Uppercase / lowercase |
| `Ctrl + Z` / `Ctrl + Y` | Undo / redo |
| `Ctrl + C` / `Ctrl + X` / `Ctrl + V` | Copy / cut / paste |

### Search & Workspace
|  |  |
| :--- | :--- |
| `Ctrl + O` / `Ctrl + P` | Quick file open & path navigator |
| `Ctrl + Shift + F` | Fuzzy project search |
| `Ctrl + F` | Find in file |
| `Ctrl + H` | Find & replace |
| `F3` / `Shift + F3` | Next / previous match |
| `Alt + C` | Toggle case sensitivity |
| `Ctrl + R` | Jump next symbol |
| `Ctrl + Shift + R` | Document symbol outline |

### Tabs & File
|  |  |
| :--- | :--- |
| `Ctrl + T` | New tab |
| `Ctrl + W` / `Middle click` | Close tab |
| `Ctrl + Tab` / `Ctrl + Shift + Tab` | Next / previous tab |
| `Alt + 1` .. `Alt + 9` | Switch to tab N |
| `Ctrl + S` / `Ctrl + Shift + S` | Save / save as |
| `Ctrl + Q` | Quit |

### Tools & Build
|  |  |
| :--- | :--- |
| `Ctrl + Shift + B` | `c3c build` |
| `F5` | `c3c run` |
| `Ctrl + F5` | `c3c compile-run <file>` |
| `Ctrl + Shift + F5` | `c3c compile <file>` |
| `F12` | Go to definition |
| `Ctrl + Space` | Trigger autocomplete |
| `Ctrl + ~` | Toggle build terminal panel |
| `Ctrl + +` / `Ctrl + -` / `Ctrl + Wheel` | Font zoom |

---

### File Overview

```text
src/
- config.c3         // Theme, colors, editor settings
- platform.c3       // Window, input, clipboard (std::gfx)
- platform_draw.c3  // Shapes and glyph atlas (OpenGL)
- piecetable.c3     // Piece table data structure, undo stack, fast search
- syntax.c3         // Colors for the tokens of the c3ls lexer
- document.c3       // Document model, cursors, Tab viewport, text actions
- workspace.c3      // Workspace, diagnostics, git marks, changes on disk
- modal.c3          // ModalState, Find/Replace, Fuzzy file picker, Grep, Symbol outline
- ui_font.c3        // Font loading (stb_truetype), fallback font chain, glyph drawing
- ui_render.c3      // Layout metrics, UI widgets, read-only render pipeline
- lsp_client.c3     // Talks to c3ls
- lsp_server.c3     // Runs c3ls (`c3ed --lsp`)
- assist.c3         // Suggestions, signatures, hover, go to definition
- markdown.c3       // Markdown for the hover popup
- snippet.c3        // Completion snippets and their placeholders
- editor.c3         // Editor coordinator, commands, keybindings, session persistence
- main.c3           // App entry point, window lifecycle, event polling loop
```