# c3ed

text editor and micro-IDE for C3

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

---

## Shortcuts

### Navigation & Cursors
|  |  |
| :--- | :--- |
| `F1` or `Ctrl + Shift + P` | Search and run every shortcut |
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
| `Shift + F12` | Find references |
| `F4` / `Shift + F4` | Next / previous reference |
| `F2` | Rename |
| `Ctrl + Alt + -` or `Alt + Left` | Go back to where the cursor was |
| `Ctrl + Shift + -` or `Alt + Right` | Go forward |
| `Ctrl + Space` | Trigger autocomplete |
| `Ctrl + ~` | Toggle build terminal panel |
| `Ctrl + Shift + M` | Toggle problems panel |
| `F8` / `Shift + F8` | Next / previous problem |
| `Click` in the panel | Open the file of an error |
| `Drag` the top of the panel | Resize it |
| `Ctrl + +` / `Ctrl + -` / `Ctrl + Wheel` | Font zoom |

---

### File Overview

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