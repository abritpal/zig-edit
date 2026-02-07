# zig-edit

A terminal text editor written in [Zig](https://ziglang.org/), inspired by Microsoft's classic `edit` command. Built from scratch as a learning exercise covering terminal I/O, gap buffers, Unicode, SIMD, and cross-platform development.

> **Note:** This is a reimplementation inspired by Microsoft's `edit`, not a 1:1 port. Not all features from the original have been implemented yet. Missing functionality may be added in future updates.

![Zig](https://img.shields.io/badge/Zig-0.14-orange)
![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-blue)
![License](https://img.shields.io/badge/license-MIT-green)

## Features

- **Full text editing** -- insert, delete, selection, clipboard (copy/cut/paste)
- **Undo/Redo** -- full edit history with Ctrl+Z / Ctrl+Y
- **Search & Replace** -- incremental search (Ctrl+F), replace (Ctrl+H), go-to-line (Ctrl+G)
- **Multi-document tabs** -- open multiple files, switch with F2
- **Mouse support** -- click to position, drag to select, scroll wheel, double-click word select, triple-click line select
- **Word wrap** -- toggle with Alt+Z, visual-only wrapping
- **File picker** -- Ctrl+O opens a directory browser with filtering
- **Unicode** -- full UTF-8 input/display, wide character support (CJK, emoji)
- **SIMD-accelerated** -- newline scanning uses `@Vector(16, u8)` for fast line counting
- **Menu bar** -- F1 opens File/Edit/Search menus
- **Syntax-highlighted UI** -- OKLab color space, line numbers, search match highlighting
- **Cross-platform** -- native support for macOS, Linux, and Windows

## Building

Requires **Zig 0.14.0** or later.

```bash
# Build
zig build

# Run
zig build run

# Run with a file
zig build run -- myfile.txt

# Run tests
zig build test

# Cross-compile for Windows
zig build -Dtarget=x86_64-windows-gnu
```

## Keyboard Shortcuts

### General

| Key | Action |
|-----|--------|
| Ctrl+S | Save file |
| Ctrl+Q | Quit (double-press to force quit with unsaved changes) |
| Ctrl+O | Open file picker |
| Ctrl+Z | Undo |
| Ctrl+Y | Redo |
| F1 | Menu bar |
| Escape | Cancel / clear selection |

### Navigation

| Key | Action |
|-----|--------|
| Arrow keys | Move cursor |
| Ctrl+Left/Right | Word movement |
| Home / End | Start / end of line |
| Page Up / Page Down | Scroll by page |
| Ctrl+G | Go to line number |

### Editing

| Key | Action |
|-----|--------|
| Ctrl+C | Copy selection |
| Ctrl+X | Cut selection |
| Ctrl+V | Paste |
| Ctrl+A | Select all |
| Ctrl+D | Duplicate line |
| Ctrl+Shift+K | Delete line |
| Tab | Insert 4 spaces |

### Search

| Key | Action |
|-----|--------|
| Ctrl+F | Find |
| Ctrl+H | Find and replace |
| F3 / Shift+F3 | Next / previous match |

### Tabs

| Key | Action |
|-----|--------|
| Ctrl+T | New tab |
| Ctrl+W | Close tab |
| F2 / Shift+F2 | Next / previous tab |

### Display

| Key | Action |
|-----|--------|
| Alt+Z | Toggle word wrap |

### Mouse

| Action | Effect |
|--------|--------|
| Click | Position cursor |
| Drag | Select text |
| Double-click | Select word |
| Triple-click | Select line |
| Scroll wheel | Scroll 3 lines |

## Project Structure

```
src/
  main.zig              -- Entry point, event loop
  editor.zig            -- Editor state, key/mouse handling, rendering

  buffer/
    gap_buffer.zig      -- Gap buffer with SIMD + UTF-8 navigation
    history.zig         -- Undo/redo edit history

  terminal/
    input.zig           -- Input parser (keyboard, SGR mouse, UTF-8)
    term.zig            -- Platform dispatcher
    term_posix.zig      -- POSIX terminal (termios, /dev/tty)
    term_windows.zig    -- Windows terminal (Console API + VT)

  render/
    framebuffer.zig     -- Cell-based framebuffer with diff rendering
    color.zig           -- OKLab perceptual color space

  platform/
    clipboard.zig       -- System clipboard (pbcopy/xclip/clip.exe)

  unicode/
    width.zig           -- Display width tables, UTF-8 decode
```

## Architecture

**Gap Buffer** -- The core data structure. Text is stored in a contiguous array with a movable gap at the edit point, giving O(1) amortized insertions and deletions at the cursor.

**Framebuffer** -- A cell grid that mirrors the terminal. Each cell stores a character, foreground/background color, and attributes. On each frame, only changed cells are written to the terminal, minimizing I/O.

**Input Parser** -- A state machine that decodes raw bytes into structured events. Handles ANSI escape sequences (CSI for arrows/function keys, SGR for mouse), xterm modifiers, and multi-byte UTF-8.

**Platform Abstraction** -- Terminal and clipboard operations are split by OS at comptime using `@import` switches on `builtin.os.tag`. The Windows implementation uses Console API with VT processing enabled, so the same ANSI escape sequences work on all platforms.

## License

MIT
