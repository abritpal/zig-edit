const std = @import("std");
const Allocator = std.mem.Allocator;
const Terminal = @import("terminal/term.zig").Terminal;
const Framebuffer = @import("render/framebuffer.zig").Framebuffer;
const Cell = @import("render/framebuffer.zig").Cell;
const Color = @import("render/framebuffer.zig").Color;
const Attrs = @import("render/framebuffer.zig").Attrs;
const GapBuffer = @import("buffer/gap_buffer.zig").GapBuffer;
const History = @import("buffer/history.zig").History;
const Clipboard = @import("platform/clipboard.zig").Clipboard;
const input = @import("terminal/input.zig");
const InputParser = input.InputParser;
const InputEvent = input.InputEvent;
const Key = input.Key;
const KeyCode = input.KeyCode;
const MouseEvent = input.MouseEvent;
const MouseEventKind = input.MouseEventKind;
const MouseButton = input.MouseButton;
const Modifiers = input.Modifiers;
const unicode_width = @import("unicode/width.zig");

/// Editor mode determines how input is handled and what UI is shown
pub const EditorMode = enum {
    normal,
    search,
    replace,
    goto_line,
    menu,
    file_picker,
};

const DirEntry = struct {
    name: []const u8,
    is_dir: bool,
};

/// A single document (buffer + metadata)
pub const Document = struct {
    allocator: Allocator,
    buffer: GapBuffer(u8),
    history: History,
    cursor_pos: usize,
    selection_anchor: ?usize,
    scroll_row: usize,
    file_path: ?[]const u8,
    dirty: bool,

    pub fn init(allocator: Allocator) Document {
        return .{
            .allocator = allocator,
            .buffer = GapBuffer(u8).init(allocator),
            .history = History.init(allocator),
            .cursor_pos = 0,
            .selection_anchor = null,
            .scroll_row = 0,
            .file_path = null,
            .dirty = false,
        };
    }

    pub fn deinit(self: *Document) void {
        self.buffer.deinit();
        self.history.deinit();
        if (self.file_path) |path| {
            self.allocator.free(path);
        }
    }

    pub fn getName(self: *const Document) []const u8 {
        if (self.file_path) |p| return std.fs.path.basename(p);
        return "[No Name]";
    }
};

/// Editor state and coordination
pub const Editor = struct {
    allocator: Allocator,
    terminal: *Terminal,
    framebuffer: Framebuffer,
    input_parser: InputParser,

    // Multi-document state
    documents: std.ArrayList(Document),
    active_doc: usize,

    // View state
    screen_width: u16,
    screen_height: u16,

    // UI settings
    show_line_numbers: bool,
    gutter_width: u16, // Width of line number gutter

    // Running state
    running: bool,
    quit_confirm: bool,
    status_message: ?[]const u8,

    // Clipboard
    clipboard: Clipboard,

    // Mode
    mode: EditorMode,

    // Search state
    search_query: [256]u8,
    search_query_len: usize,
    search_matches: std.ArrayList(usize), // Buffer positions of matches
    search_current: usize, // Index into search_matches
    search_cursor_backup: usize, // Cursor position before search started

    // Replace state (shares search_query for "find" field)
    replace_text: [256]u8,
    replace_text_len: usize,
    replace_active_field: enum { find, replace }, // Which field is active

    // Go-to-line state
    goto_line_buf: [16]u8,
    goto_line_len: usize,

    // Menu state
    menu_active: usize, // Active menu index (0=File, 1=Edit, 2=Search)
    menu_open: bool, // Is dropdown open
    menu_item: usize, // Selected item within dropdown

    // Word wrap
    word_wrap: bool,

    // File picker state
    file_picker_path: [1024]u8,
    file_picker_path_len: usize,
    file_picker_entries: std.ArrayList(DirEntry),
    file_picker_filtered: std.ArrayList(usize), // indices into entries
    file_picker_selected: usize,
    file_picker_scroll: usize,
    file_picker_filter: [256]u8,
    file_picker_filter_len: usize,

    // Mouse state
    mouse_selecting: bool,
    last_click_time: i64,
    last_click_pos: usize,
    click_count: u8,

    const Self = @This();

    // Convenience accessors for active document fields
    inline fn doc(self: *Self) *Document {
        return &self.documents.items[self.active_doc];
    }

    inline fn constDoc(self: *const Self) *const Document {
        return &self.documents.items[self.active_doc];
    }

    pub fn init(allocator: Allocator, terminal: *Terminal) !Self {
        const size = try terminal.getSize();

        var docs = std.ArrayList(Document).init(allocator);
        try docs.append(Document.init(allocator));

        return Self{
            .allocator = allocator,
            .terminal = terminal,
            .framebuffer = try Framebuffer.init(allocator, size.cols, size.rows),
            .input_parser = .{},
            .documents = docs,
            .active_doc = 0,
            .screen_width = size.cols,
            .screen_height = size.rows,
            .show_line_numbers = true,
            .gutter_width = 5, // "1234 " format
            .running = true,
            .quit_confirm = false,
            .status_message = null,
            .clipboard = Clipboard.init(allocator),
            .mode = .normal,
            .search_query = undefined,
            .search_query_len = 0,
            .search_matches = std.ArrayList(usize).init(allocator),
            .search_current = 0,
            .search_cursor_backup = 0,
            .replace_text = undefined,
            .replace_text_len = 0,
            .replace_active_field = .find,
            .goto_line_buf = undefined,
            .goto_line_len = 0,
            .menu_active = 0,
            .menu_open = false,
            .menu_item = 0,
            .file_picker_path = undefined,
            .file_picker_path_len = 0,
            .file_picker_entries = std.ArrayList(DirEntry).init(allocator),
            .file_picker_filtered = std.ArrayList(usize).init(allocator),
            .file_picker_selected = 0,
            .file_picker_scroll = 0,
            .file_picker_filter = undefined,
            .file_picker_filter_len = 0,
            .word_wrap = false,
            .mouse_selecting = false,
            .last_click_time = 0,
            .last_click_pos = 0,
            .click_count = 0,
        };
    }

    pub fn deinit(self: *Self) void {
        self.framebuffer.deinit();
        for (self.documents.items) |*d| {
            d.deinit();
        }
        self.documents.deinit();
        self.search_matches.deinit();
        self.freePickerEntries();
        self.file_picker_entries.deinit();
        self.file_picker_filtered.deinit();
    }

    /// Open a file for editing (in the active document)
    pub fn openFile(self: *Self, path: []const u8) !void {
        const d = self.doc();
        const file = std.fs.cwd().openFile(path, .{}) catch |err| {
            if (err == error.FileNotFound) {
                // New file - just set the path
                d.file_path = try self.allocator.dupe(u8, path);
                self.status_message = "New file";
                return;
            }
            return err;
        };
        defer file.close();

        const content = try file.readToEndAlloc(self.allocator, 10 * 1024 * 1024);
        defer self.allocator.free(content);

        d.buffer.deinit();
        d.buffer = try GapBuffer(u8).initWithContent(self.allocator, content);

        if (d.file_path) |old_path| {
            self.allocator.free(old_path);
        }
        d.file_path = try self.allocator.dupe(u8, path);
        d.cursor_pos = 0;
        d.scroll_row = 0;
        d.dirty = false;
        d.history.clear(); // Clear history on file load
        self.status_message = "File loaded";
    }

    /// Save the current file
    pub fn saveFile(self: *Self) !void {
        const d = self.doc();
        const path = d.file_path orelse {
            self.status_message = "No file name";
            return;
        };

        const content = try d.buffer.toOwnedSlice();
        defer self.allocator.free(content);

        const file = try std.fs.cwd().createFile(path, .{});
        defer file.close();

        try file.writeAll(content);
        d.dirty = false;
        self.status_message = "File saved";
    }

    /// Open a new empty tab
    fn newTab(self: *Self) !void {
        try self.documents.append(Document.init(self.allocator));
        self.active_doc = self.documents.items.len - 1;
        self.status_message = "New tab";
    }

    /// Close the active tab
    fn closeTab(self: *Self) void {
        if (self.documents.items.len <= 1) {
            self.status_message = "Last tab";
            return;
        }
        var d = &self.documents.items[self.active_doc];
        d.deinit();
        _ = self.documents.orderedRemove(self.active_doc);
        if (self.active_doc >= self.documents.items.len) {
            self.active_doc = self.documents.items.len - 1;
        }
        self.status_message = "Tab closed";
    }

    /// Switch to next tab
    fn nextTab(self: *Self) void {
        if (self.documents.items.len > 1) {
            self.active_doc = (self.active_doc + 1) % self.documents.items.len;
        }
    }

    /// Switch to previous tab
    fn prevTab(self: *Self) void {
        if (self.documents.items.len > 1) {
            if (self.active_doc == 0) {
                self.active_doc = self.documents.items.len - 1;
            } else {
                self.active_doc -= 1;
            }
        }
    }

    /// Handle input from terminal
    pub fn handleInput(self: *Self) !void {
        var buf: [64]u8 = undefined;
        const n = try self.terminal.read(&buf);

        if (n == 0) return;

        for (buf[0..n]) |byte| {
            if (self.input_parser.feed(byte)) |event| {
                switch (event) {
                    .key => |key| try self.processKey(key),
                    .mouse => |mouse| try self.processMouseEvent(mouse),
                }
            }
        }
    }

    fn processKey(self: *Self, key: Key) !void {
        // Reset quit confirmation on any key that isn't Ctrl+Q
        if (self.quit_confirm) {
            const is_ctrl_q = key.mods.ctrl and key.code == .char and key.code.char == 'q';
            if (!is_ctrl_q) {
                self.quit_confirm = false;
            }
        }
        switch (self.mode) {
            .normal => try self.processNormalKey(key),
            .search => try self.processSearchKey(key),
            .replace => try self.processReplaceKey(key),
            .goto_line => try self.processGotoLineKey(key),
            .menu => try self.processMenuKey(key),
            .file_picker => try self.processFilePickerKey(key),
        }
    }

    fn processNormalKey(self: *Self, key: Key) !void {
        // Check for Ctrl+key combinations first
        if (key.mods.ctrl) {
            switch (key.code) {
                .char => |c| {
                    switch (c) {
                        'q' => {
                            // Check for unsaved changes
                            if (self.doc().dirty) {
                                if (self.quit_confirm) {
                                    self.running = false;
                                } else {
                                    self.quit_confirm = true;
                                    self.status_message = "Unsaved changes! Press Ctrl+Q again to quit";
                                }
                            } else {
                                self.running = false;
                            }
                            return;
                        },
                        's' => {
                            try self.saveFile();
                            return;
                        },
                        'z' => {
                            // Undo
                            if (self.doc().history.undo(&self.doc().buffer)) |new_pos| {
                                self.doc().cursor_pos = new_pos;
                                self.doc().dirty = self.doc().history.canUndo();
                                self.status_message = "Undo";
                            } else {
                                self.status_message = "Nothing to undo";
                            }
                            return;
                        },
                        'y' => {
                            // Redo
                            if (self.doc().history.redo(&self.doc().buffer)) |new_pos| {
                                self.doc().cursor_pos = new_pos;
                                self.doc().dirty = true;
                                self.status_message = "Redo";
                            } else {
                                self.status_message = "Nothing to redo";
                            }
                            return;
                        },
                        'c' => {
                            // Copy selection
                            try self.copySelection();
                            return;
                        },
                        'x' => {
                            // Cut selection
                            try self.cutSelection();
                            return;
                        },
                        'v' => {
                            // Paste
                            try self.pasteFromClipboard();
                            return;
                        },
                        'a' => {
                            // Select all
                            self.doc().selection_anchor = 0;
                            self.doc().cursor_pos = self.doc().buffer.len();
                            self.status_message = "Selected all";
                            return;
                        },
                        'f' => {
                            // Open search
                            self.enterSearchMode();
                            return;
                        },
                        'h' => {
                            // Open replace
                            self.enterReplaceMode();
                            return;
                        },
                        'g' => {
                            // Go to line
                            self.enterGotoLineMode();
                            return;
                        },
                        't' => {
                            // New tab
                            try self.newTab();
                            return;
                        },
                        'w' => {
                            // Close tab
                            self.closeTab();
                            return;
                        },
                        'o' => {
                            // Open file picker
                            try self.enterFilePickerMode();
                            return;
                        },
                        'd' => {
                            // Duplicate current line
                            try self.duplicateLine();
                            return;
                        },
                        'k' => {
                            if (key.mods.shift) {
                                // Ctrl+Shift+K: delete current line
                                try self.deleteLine();
                                return;
                            }
                        },
                        else => {},
                    }
                },
                else => {},
            }
        }

        // Alt+Z = toggle word wrap
        if (key.mods.alt and !key.mods.ctrl and key.code == .char) {
            if (key.code.char == 'z') {
                self.word_wrap = !self.word_wrap;
                self.status_message = if (self.word_wrap) "Word wrap ON" else "Word wrap OFF";
                return;
            }
        }

        // F1 or Alt+F = open menu
        if (key.code == .f1 and !key.mods.shift and !key.mods.ctrl) {
            self.mode = .menu;
            self.menu_active = 0;
            self.menu_item = 0;
            return;
        }

        // F2 = next tab, Shift+F2 = prev tab
        if (key.code == .f2 and !key.mods.ctrl) {
            if (key.mods.shift) {
                self.prevTab();
            } else {
                self.nextTab();
            }
            return;
        }

        // F3 = find next, Shift+F3 = find previous (works in normal mode too)
        if (key.code == .f3) {
            if (self.search_query_len > 0) {
                if (key.mods.shift) {
                    self.searchPrev();
                } else {
                    self.searchNext();
                }
            }
            return;
        }

        // Handle selection: if shift is held and moving, start/extend selection
        const extending_selection = key.mods.shift;
        if (extending_selection and self.doc().selection_anchor == null) {
            self.doc().selection_anchor = self.doc().cursor_pos;
        }

        switch (key.code) {
            .char => |c| {
                // Delete selection if any, then insert character
                if (self.doc().selection_anchor != null) {
                    try self.deleteSelection();
                }
                if (c >= 32) {
                    // Encode Unicode codepoint to UTF-8
                    var utf8_bytes: [4]u8 = undefined;
                    const byte_len = std.unicode.utf8Encode(c, &utf8_bytes) catch 0;
                    if (byte_len > 0) {
                        const bytes = utf8_bytes[0..byte_len];
                        try self.doc().history.record(.insert, self.doc().cursor_pos, bytes);
                        try self.doc().buffer.insert(self.doc().cursor_pos, bytes);
                        self.doc().cursor_pos += byte_len;
                        self.doc().dirty = true;
                    }
                }
            },
            .enter => {
                if (self.doc().selection_anchor != null) {
                    try self.deleteSelection();
                }
                try self.doc().history.recordInsert(self.doc().cursor_pos, '\n');
                try self.doc().buffer.insertOne(self.doc().cursor_pos, '\n');
                self.doc().cursor_pos += 1;
                self.doc().dirty = true;
            },
            .tab => {
                if (self.doc().selection_anchor != null) {
                    try self.deleteSelection();
                }
                // Insert 4 spaces for tab
                try self.doc().history.record(.insert, self.doc().cursor_pos, "    ");
                try self.doc().buffer.insert(self.doc().cursor_pos, "    ");
                self.doc().cursor_pos += 4;
                self.doc().dirty = true;
            },
            .backspace => {
                if (self.doc().selection_anchor != null) {
                    try self.deleteSelection();
                } else if (self.doc().cursor_pos > 0) {
                    self.doc().cursor_pos -= 1;
                    // Record what we're deleting before deleting it
                    const deleted_char = self.doc().buffer.get(self.doc().cursor_pos);
                    try self.doc().history.recordDelete(self.doc().cursor_pos, deleted_char);
                    self.doc().buffer.deleteOne(self.doc().cursor_pos);
                    self.doc().dirty = true;
                }
            },
            .delete => {
                if (self.doc().selection_anchor != null) {
                    try self.deleteSelection();
                } else if (self.doc().cursor_pos < self.doc().buffer.len()) {
                    // Record what we're deleting before deleting it
                    const deleted_char = self.doc().buffer.get(self.doc().cursor_pos);
                    try self.doc().history.recordDelete(self.doc().cursor_pos, deleted_char);
                    self.doc().buffer.deleteOne(self.doc().cursor_pos);
                    self.doc().dirty = true;
                }
            },
            .left => {
                if (!extending_selection) self.doc().selection_anchor = null;
                if (key.mods.ctrl) {
                    // Ctrl+Left: word movement
                    self.doc().cursor_pos = self.doc().buffer.findPrevWord(self.doc().cursor_pos);
                } else {
                    // UTF-8 aware: move back by one codepoint
                    self.doc().cursor_pos = self.doc().buffer.prevCodepoint(self.doc().cursor_pos);
                }
            },
            .right => {
                if (!extending_selection) self.doc().selection_anchor = null;
                if (key.mods.ctrl) {
                    // Ctrl+Right: word movement
                    self.doc().cursor_pos = self.doc().buffer.findNextWord(self.doc().cursor_pos);
                } else {
                    // UTF-8 aware: move forward by one codepoint
                    self.doc().cursor_pos = self.doc().buffer.nextCodepoint(self.doc().cursor_pos);
                }
            },
            .up => {
                if (!extending_selection) self.doc().selection_anchor = null;
                self.moveCursorVertical(-1);
            },
            .down => {
                if (!extending_selection) self.doc().selection_anchor = null;
                self.moveCursorVertical(1);
            },
            .home => {
                if (!extending_selection) self.doc().selection_anchor = null;
                self.doc().cursor_pos = self.doc().buffer.findLineStart(self.doc().cursor_pos);
            },
            .end => {
                if (!extending_selection) self.doc().selection_anchor = null;
                self.doc().cursor_pos = self.doc().buffer.findLineEnd(self.doc().cursor_pos);
            },
            .escape => {
                // Clear selection
                self.doc().selection_anchor = null;
            },
            .page_up => {
                if (!extending_selection) self.doc().selection_anchor = null;
                const visible_lines = self.screen_height - 2; // Account for status bar
                var i: u16 = 0;
                while (i < visible_lines) : (i += 1) {
                    self.moveCursorVertical(-1);
                }
            },
            .page_down => {
                if (!extending_selection) self.doc().selection_anchor = null;
                const visible_lines = self.screen_height - 2;
                var i: u16 = 0;
                while (i < visible_lines) : (i += 1) {
                    self.moveCursorVertical(1);
                }
            },
            else => {},
        }
    }

    // ===== Mouse Handling =====

    fn processMouseEvent(self: *Self, mouse: MouseEvent) !void {
        switch (mouse.kind) {
            .press => {
                if (mouse.button == .left) {
                    if (self.screenToBufferPos(mouse.x, mouse.y)) |buf_pos| {
                        // Multi-click detection (500ms threshold)
                        const now = std.time.milliTimestamp();
                        if (now - self.last_click_time < 500 and buf_pos == self.last_click_pos) {
                            self.click_count += 1;
                        } else {
                            self.click_count = 1;
                        }
                        self.last_click_time = now;
                        self.last_click_pos = buf_pos;

                        switch (self.click_count) {
                            1 => {
                                // Single click: position cursor, clear selection
                                self.doc().cursor_pos = buf_pos;
                                self.doc().selection_anchor = null;
                                self.mouse_selecting = true;
                            },
                            2 => {
                                // Double click: select word
                                const word_start = self.doc().buffer.findPrevWord(buf_pos + 1);
                                const word_end = self.doc().buffer.findNextWord(buf_pos);
                                // findNextWord skips past whitespace, we want end of current word
                                var end = buf_pos;
                                while (end < self.doc().buffer.len()) {
                                    const c = self.doc().buffer.get(end);
                                    if (c == ' ' or c == '\t' or c == '\n') break;
                                    end += 1;
                                }
                                _ = word_end;
                                self.doc().selection_anchor = word_start;
                                self.doc().cursor_pos = end;
                                self.mouse_selecting = false;
                            },
                            else => {
                                // Triple click: select line
                                const line_start = self.doc().buffer.findLineStart(buf_pos);
                                var line_end = self.doc().buffer.findLineEnd(buf_pos);
                                if (line_end < self.doc().buffer.len()) line_end += 1; // include \n
                                self.doc().selection_anchor = line_start;
                                self.doc().cursor_pos = line_end;
                                self.mouse_selecting = false;
                                self.click_count = 0; // Reset after triple
                            },
                        }
                    }
                }
            },
            .drag => {
                if (mouse.button == .left and self.mouse_selecting) {
                    if (self.screenToBufferPos(mouse.x, mouse.y)) |buf_pos| {
                        if (self.doc().selection_anchor == null) {
                            self.doc().selection_anchor = self.doc().cursor_pos;
                        }
                        self.doc().cursor_pos = buf_pos;
                    }
                }
            },
            .release => {
                self.mouse_selecting = false;
            },
            .scroll_up => {
                if (self.doc().scroll_row >= 3) {
                    self.doc().scroll_row -= 3;
                } else {
                    self.doc().scroll_row = 0;
                }
                // Move cursor into view if needed
                const visible_lines = if (self.screen_height > 2) self.screen_height - 2 else 1;
                const cursor_line = self.doc().buffer.getLineNumber(self.doc().cursor_pos);
                if (cursor_line >= self.doc().scroll_row + visible_lines) {
                    // Move cursor up to visible area
                    var i: usize = 0;
                    while (i < 3) : (i += 1) {
                        self.moveCursorVertical(-1);
                    }
                }
            },
            .scroll_down => {
                self.doc().scroll_row += 3;
                // Clamp scroll_row to max
                const total_lines = self.doc().buffer.countLines();
                if (self.doc().scroll_row >= total_lines) {
                    self.doc().scroll_row = if (total_lines > 0) total_lines - 1 else 0;
                }
                // Move cursor into view if needed
                const cursor_line = self.doc().buffer.getLineNumber(self.doc().cursor_pos);
                if (cursor_line < self.doc().scroll_row) {
                    var i: usize = 0;
                    while (i < 3) : (i += 1) {
                        self.moveCursorVertical(1);
                    }
                }
            },
        }
    }

    /// Convert screen coordinates to buffer position
    fn screenToBufferPos(self: *Self, screen_x: u16, screen_y: u16) ?usize {
        const tab_bar_offset: u16 = if (self.documents.items.len > 1) 1 else 0;
        if (screen_y < tab_bar_offset) return null;

        const text_start: u16 = if (self.show_line_numbers) self.gutter_width else 0;
        const target_row = screen_y - tab_bar_offset;
        const target_col: u16 = if (screen_x >= text_start) screen_x - text_start else 0;

        // Walk through buffer from scroll position
        var line_num: usize = 0;
        var pos: usize = 0;

        // Skip to scroll_row
        while (line_num < self.doc().scroll_row and pos < self.doc().buffer.len()) {
            if (self.doc().buffer.get(pos) == '\n') {
                line_num += 1;
            }
            pos += 1;
        }

        // Skip to target row
        var current_row: usize = 0;
        while (current_row < target_row and pos < self.doc().buffer.len()) {
            if (self.doc().buffer.get(pos) == '\n') {
                current_row += 1;
            }
            pos += 1;
        }

        if (current_row < target_row) {
            // Clicked below last line
            return self.doc().buffer.len();
        }

        // Now walk columns to find target_col
        var col: u16 = 0;
        while (pos < self.doc().buffer.len() and col < target_col) {
            const c = self.doc().buffer.get(pos);
            if (c == '\n') break;
            if (c == '\t') {
                const tab_width: u16 = 4;
                col += tab_width - (col % tab_width);
            } else if (c >= 0x80) {
                const decoded = self.doc().buffer.getCodepoint(pos);
                const width = unicode_width.codePointWidth(decoded.cp);
                col += @intCast(width);
                pos += decoded.len;
                continue;
            } else {
                col += 1;
            }
            pos += 1;
        }

        return pos;
    }

    // ===== Search Mode =====

    fn enterSearchMode(self: *Self) void {
        self.mode = .search;
        self.search_cursor_backup = self.doc().cursor_pos;
        // Keep existing query if any (allows re-search)
    }

    fn exitSearchMode(self: *Self, keep_position: bool) void {
        self.mode = .normal;
        if (!keep_position) {
            self.doc().cursor_pos = self.search_cursor_backup;
        }
        self.search_matches.clearRetainingCapacity();
    }

    fn processSearchKey(self: *Self, key: Key) !void {
        if (key.code == .escape) {
            self.exitSearchMode(false);
            self.status_message = "Search cancelled";
            return;
        }

        if (key.code == .enter) {
            if (key.mods.shift) {
                self.searchPrev();
            } else {
                // Confirm search and return to normal mode at current match
                self.exitSearchMode(true);
                self.status_message = null;
            }
            return;
        }

        if (key.code == .f3) {
            if (key.mods.shift) {
                self.searchPrev();
            } else {
                self.searchNext();
            }
            return;
        }

        if (key.code == .backspace) {
            if (self.search_query_len > 0) {
                self.search_query_len -= 1;
                self.updateSearch();
            }
            return;
        }

        // Ctrl+H from search -> switch to replace mode
        if (key.mods.ctrl and key.code == .char and key.code.char == 'h') {
            self.mode = .replace;
            self.replace_active_field = .find;
            return;
        }

        switch (key.code) {
            .char => |c| {
                if (c >= 32 and c < 127 and self.search_query_len < self.search_query.len) {
                    self.search_query[self.search_query_len] = @intCast(c);
                    self.search_query_len += 1;
                    self.updateSearch();
                }
            },
            else => {},
        }
    }

    fn updateSearch(self: *Self) void {
        self.search_matches.clearRetainingCapacity();
        if (self.search_query_len == 0) return;

        const query = self.search_query[0..self.search_query_len];
        const buf_len = self.doc().buffer.len();

        // Find all matches
        var pos: usize = 0;
        while (pos + query.len <= buf_len) {
            var matched = true;
            for (query, 0..) |qc, i| {
                if (self.doc().buffer.get(pos + i) != qc) {
                    matched = false;
                    break;
                }
            }
            if (matched) {
                self.search_matches.append(pos) catch break;
                pos += 1; // Allow overlapping matches
            } else {
                pos += 1;
            }
        }

        // Jump to nearest match after cursor
        if (self.search_matches.items.len > 0) {
            self.search_current = 0;
            for (self.search_matches.items, 0..) |match_pos, i| {
                if (match_pos >= self.search_cursor_backup) {
                    self.search_current = i;
                    break;
                }
            }
            self.doc().cursor_pos = self.search_matches.items[self.search_current];
        }
    }

    fn searchNext(self: *Self) void {
        if (self.search_matches.items.len == 0) return;
        self.search_current = (self.search_current + 1) % self.search_matches.items.len;
        self.doc().cursor_pos = self.search_matches.items[self.search_current];
    }

    fn searchPrev(self: *Self) void {
        if (self.search_matches.items.len == 0) return;
        if (self.search_current == 0) {
            self.search_current = self.search_matches.items.len - 1;
        } else {
            self.search_current -= 1;
        }
        self.doc().cursor_pos = self.search_matches.items[self.search_current];
    }

    /// Check if a buffer position is within any search match
    fn isSearchMatch(self: *const Self, pos: usize) bool {
        if (self.search_query_len == 0) return false;
        for (self.search_matches.items) |match_pos| {
            if (pos >= match_pos and pos < match_pos + self.search_query_len) {
                return true;
            }
            if (match_pos > pos) break; // Matches are sorted
        }
        return false;
    }

    /// Check if a buffer position is within the current (active) search match
    fn isCurrentMatch(self: *const Self, pos: usize) bool {
        if (self.search_matches.items.len == 0) return false;
        const match_pos = self.search_matches.items[self.search_current];
        return pos >= match_pos and pos < match_pos + self.search_query_len;
    }

    // ===== Replace Mode =====

    fn enterReplaceMode(self: *Self) void {
        self.mode = .replace;
        self.search_cursor_backup = self.doc().cursor_pos;
        self.replace_active_field = .find;
        self.replace_text_len = 0;
    }

    fn processReplaceKey(self: *Self, key: Key) !void {
        if (key.code == .escape) {
            self.exitSearchMode(false);
            self.status_message = "Replace cancelled";
            return;
        }

        if (key.code == .tab) {
            // Switch between find/replace fields
            self.replace_active_field = if (self.replace_active_field == .find) .replace else .find;
            return;
        }

        if (key.code == .enter) {
            // Replace current match and go to next
            try self.replaceCurrentMatch();
            return;
        }

        // Ctrl+A = replace all
        if (key.mods.ctrl and key.code == .char and key.code.char == 'a') {
            try self.replaceAll();
            return;
        }

        if (key.code == .f3) {
            if (key.mods.shift) {
                self.searchPrev();
            } else {
                self.searchNext();
            }
            return;
        }

        if (key.code == .backspace) {
            switch (self.replace_active_field) {
                .find => {
                    if (self.search_query_len > 0) {
                        self.search_query_len -= 1;
                        self.updateSearch();
                    }
                },
                .replace => {
                    if (self.replace_text_len > 0) {
                        self.replace_text_len -= 1;
                    }
                },
            }
            return;
        }

        switch (key.code) {
            .char => |c| {
                if (c >= 32 and c < 127) {
                    switch (self.replace_active_field) {
                        .find => {
                            if (self.search_query_len < self.search_query.len) {
                                self.search_query[self.search_query_len] = @intCast(c);
                                self.search_query_len += 1;
                                self.updateSearch();
                            }
                        },
                        .replace => {
                            if (self.replace_text_len < self.replace_text.len) {
                                self.replace_text[self.replace_text_len] = @intCast(c);
                                self.replace_text_len += 1;
                            }
                        },
                    }
                }
            },
            else => {},
        }
    }

    fn replaceCurrentMatch(self: *Self) !void {
        if (self.search_matches.items.len == 0) return;
        const match_pos = self.search_matches.items[self.search_current];
        const find_text = self.search_query[0..self.search_query_len];
        const repl_text = self.replace_text[0..self.replace_text_len];

        // Record the delete
        const deleted_text = try self.allocator.alloc(u8, find_text.len);
        defer self.allocator.free(deleted_text);
        for (0..find_text.len) |i| {
            deleted_text[i] = self.doc().buffer.get(match_pos + i);
        }
        try self.doc().history.record(.delete, match_pos, deleted_text);
        self.doc().buffer.delete(match_pos, match_pos + find_text.len);

        // Record the insert
        if (repl_text.len > 0) {
            try self.doc().history.record(.insert, match_pos, repl_text);
            try self.doc().buffer.insert(match_pos, repl_text);
        }

        self.doc().dirty = true;
        self.doc().cursor_pos = match_pos + repl_text.len;

        // Refresh search matches
        self.updateSearch();

        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Replaced 1 occurrence", .{}) catch "Replaced";
        self.status_message = msg;
    }

    fn replaceAll(self: *Self) !void {
        if (self.search_matches.items.len == 0) return;
        const find_text = self.search_query[0..self.search_query_len];
        const repl_text = self.replace_text[0..self.replace_text_len];

        var count: usize = 0;
        // Replace from end to start to preserve positions
        var i: usize = self.search_matches.items.len;
        while (i > 0) {
            i -= 1;
            const match_pos = self.search_matches.items[i];

            // Record delete
            const deleted_text = try self.allocator.alloc(u8, find_text.len);
            defer self.allocator.free(deleted_text);
            for (0..find_text.len) |j| {
                deleted_text[j] = self.doc().buffer.get(match_pos + j);
            }
            try self.doc().history.record(.delete, match_pos, deleted_text);
            self.doc().buffer.delete(match_pos, match_pos + find_text.len);

            // Record insert
            if (repl_text.len > 0) {
                try self.doc().history.record(.insert, match_pos, repl_text);
                try self.doc().buffer.insert(match_pos, repl_text);
            }

            count += 1;
        }

        self.doc().dirty = true;
        self.search_matches.clearRetainingCapacity();

        var buf: [64]u8 = undefined;
        self.status_message = std.fmt.bufPrint(&buf, "Replaced {d} occurrences", .{count}) catch "Replaced all";
        self.mode = .normal;
    }

    // ===== Go to Line Mode =====

    fn enterGotoLineMode(self: *Self) void {
        self.mode = .goto_line;
        self.goto_line_len = 0;
    }

    fn processGotoLineKey(self: *Self, key: Key) !void {
        if (key.code == .escape) {
            self.mode = .normal;
            self.status_message = "Cancelled";
            return;
        }

        if (key.code == .enter) {
            // Parse and jump to line
            if (self.goto_line_len > 0) {
                const line_str = self.goto_line_buf[0..self.goto_line_len];
                if (std.fmt.parseInt(usize, line_str, 10)) |target_line| {
                    self.gotoLine(target_line);
                } else |_| {
                    self.status_message = "Invalid line number";
                }
            }
            self.mode = .normal;
            return;
        }

        if (key.code == .backspace) {
            if (self.goto_line_len > 0) {
                self.goto_line_len -= 1;
            }
            return;
        }

        switch (key.code) {
            .char => |c| {
                if (c >= '0' and c <= '9' and self.goto_line_len < self.goto_line_buf.len) {
                    self.goto_line_buf[self.goto_line_len] = @intCast(c);
                    self.goto_line_len += 1;
                }
            },
            else => {},
        }
    }

    fn gotoLine(self: *Self, target: usize) void {
        if (target == 0) return;
        const line = target - 1; // Convert to 0-indexed

        var pos: usize = 0;
        var current_line: usize = 0;

        while (pos < self.doc().buffer.len() and current_line < line) {
            if (self.doc().buffer.get(pos) == '\n') {
                current_line += 1;
            }
            pos += 1;
        }

        self.doc().cursor_pos = pos;
        self.doc().selection_anchor = null;

        var buf: [64]u8 = undefined;
        self.status_message = std.fmt.bufPrint(&buf, "Line {d}", .{target}) catch "Jumped";
    }

    // ===== Menu Mode =====

    fn processMenuKey(self: *Self, key: Key) !void {
        if (key.code == .escape) {
            self.mode = .normal;
            return;
        }

        switch (key.code) {
            .left => {
                if (self.menu_active == 0) {
                    self.menu_active = 2; // Wrap to last menu
                } else {
                    self.menu_active -= 1;
                }
                self.menu_item = 0;
            },
            .right => {
                self.menu_active = (self.menu_active + 1) % 3;
                self.menu_item = 0;
            },
            .up => {
                const max_items = self.getMenuItemCount();
                if (self.menu_item == 0) {
                    self.menu_item = max_items - 1;
                } else {
                    self.menu_item -= 1;
                }
            },
            .down => {
                const max_items = self.getMenuItemCount();
                self.menu_item = (self.menu_item + 1) % max_items;
            },
            .enter => {
                try self.executeMenuItem();
                self.mode = .normal;
            },
            else => {
                // Alt key released or unknown - close menu
                if (!key.mods.alt) {
                    self.mode = .normal;
                }
            },
        }
    }

    fn getMenuItemCount(self: *const Self) usize {
        return switch (self.menu_active) {
            0 => 3, // File: New, Open, Save, Quit
            1 => 4, // Edit: Undo, Redo, Cut, Copy, Paste
            2 => 3, // Search: Find, Replace, Go to Line
            else => 1,
        };
    }

    fn executeMenuItem(self: *Self) !void {
        switch (self.menu_active) {
            0 => switch (self.menu_item) { // File
                0 => try self.saveFile(), // Save
                1 => try self.enterFilePickerMode(), // Open
                2 => self.running = false, // Quit
                else => {},
            },
            1 => switch (self.menu_item) { // Edit
                0 => { // Undo
                    if (self.doc().history.undo(&self.doc().buffer)) |new_pos| {
                        self.doc().cursor_pos = new_pos;
                        self.doc().dirty = self.doc().history.canUndo();
                        self.status_message = "Undo";
                    }
                },
                1 => { // Redo
                    if (self.doc().history.redo(&self.doc().buffer)) |new_pos| {
                        self.doc().cursor_pos = new_pos;
                        self.doc().dirty = true;
                        self.status_message = "Redo";
                    }
                },
                2 => try self.cutSelection(), // Cut
                3 => try self.pasteFromClipboard(), // Paste
                else => {},
            },
            2 => switch (self.menu_item) { // Search
                0 => self.enterSearchMode(), // Find
                1 => self.enterReplaceMode(), // Replace
                2 => self.enterGotoLineMode(), // Go to Line
                else => {},
            },
            else => {},
        }
    }

    /// Get the selection range (start, end) where start < end
    fn getSelectionRange(self: *const Self) ?struct { start: usize, end: usize } {
        const d = self.constDoc();
        const anchor = d.selection_anchor orelse return null;
        if (anchor == d.cursor_pos) return null;
        return if (anchor < d.cursor_pos)
            .{ .start = anchor, .end = d.cursor_pos }
        else
            .{ .start = d.cursor_pos, .end = anchor };
    }

    /// Delete the current selection
    fn deleteSelection(self: *Self) !void {
        const range = self.getSelectionRange() orelse return;

        // Capture deleted text for history
        const deleted_len = range.end - range.start;
        const deleted_text = try self.allocator.alloc(u8, deleted_len);
        defer self.allocator.free(deleted_text);

        for (0..deleted_len) |i| {
            deleted_text[i] = self.doc().buffer.get(range.start + i);
        }

        try self.doc().history.record(.delete, range.start, deleted_text);
        self.doc().buffer.delete(range.start, range.end);
        self.doc().cursor_pos = range.start;
        self.doc().selection_anchor = null;
        self.doc().dirty = true;
    }

    /// Copy selection to clipboard
    fn copySelection(self: *Self) !void {
        const range = self.getSelectionRange() orelse {
            self.status_message = "Nothing selected";
            return;
        };

        const len = range.end - range.start;
        const text = try self.allocator.alloc(u8, len);
        defer self.allocator.free(text);

        for (0..len) |i| {
            text[i] = self.doc().buffer.get(range.start + i);
        }

        self.clipboard.copy(text) catch {
            self.status_message = "Copy failed";
            return;
        };
        self.status_message = "Copied";
    }

    /// Cut selection to clipboard
    fn cutSelection(self: *Self) !void {
        const range = self.getSelectionRange() orelse {
            self.status_message = "Nothing selected";
            return;
        };

        const len = range.end - range.start;
        const text = try self.allocator.alloc(u8, len);
        defer self.allocator.free(text);

        for (0..len) |i| {
            text[i] = self.doc().buffer.get(range.start + i);
        }

        self.clipboard.copy(text) catch {
            self.status_message = "Cut failed";
            return;
        };

        try self.deleteSelection();
        self.status_message = "Cut";
    }

    /// Paste from clipboard
    fn pasteFromClipboard(self: *Self) !void {
        // Delete selection first if any
        if (self.doc().selection_anchor != null) {
            try self.deleteSelection();
        }

        const text = self.clipboard.paste() catch {
            self.status_message = "Paste failed";
            return;
        };
        defer self.allocator.free(text);

        if (text.len == 0) {
            self.status_message = "Clipboard empty";
            return;
        }

        try self.doc().history.record(.insert, self.doc().cursor_pos, text);
        try self.doc().buffer.insert(self.doc().cursor_pos, text);
        self.doc().cursor_pos += text.len;
        self.doc().dirty = true;
        self.status_message = "Pasted";
    }

    fn moveCursorVertical(self: *Self, delta: i32) void {
        const current_line_start = self.doc().buffer.findLineStart(self.doc().cursor_pos);
        const current_col = self.doc().cursor_pos - current_line_start;

        if (delta < 0) {
            // Move up
            if (current_line_start == 0) return; // Already at first line

            const prev_line_end = current_line_start - 1; // Position of \n
            const prev_line_start = self.doc().buffer.findLineStart(prev_line_end);
            const prev_line_len = prev_line_end - prev_line_start;

            self.doc().cursor_pos = prev_line_start + @min(current_col, prev_line_len);
        } else {
            // Move down
            const current_line_end = self.doc().buffer.findLineEnd(self.doc().cursor_pos);
            if (current_line_end >= self.doc().buffer.len()) return; // Already at last line

            const next_line_start = current_line_end + 1;
            const next_line_end = self.doc().buffer.findLineEnd(next_line_start);
            const next_line_len = next_line_end - next_line_start;

            self.doc().cursor_pos = next_line_start + @min(current_col, next_line_len);
        }
    }

    /// Delete the entire current line
    fn deleteLine(self: *Self) !void {
        const d = self.doc();
        const line_start = d.buffer.findLineStart(d.cursor_pos);
        var line_end = d.buffer.findLineEnd(d.cursor_pos);

        // Include the newline character if there is one
        if (line_end < d.buffer.len()) {
            line_end += 1; // include \n
        } else if (line_start > 0) {
            // Last line without trailing newline - delete the preceding newline too
            const adjusted_start = line_start - 1;
            const len = line_end - adjusted_start;
            const deleted = try self.allocator.alloc(u8, len);
            defer self.allocator.free(deleted);
            for (0..len) |i| {
                deleted[i] = d.buffer.get(adjusted_start + i);
            }
            try d.history.record(.delete, adjusted_start, deleted);
            d.buffer.delete(adjusted_start, line_end);
            d.cursor_pos = @min(adjusted_start, d.buffer.len());
            d.dirty = true;
            d.selection_anchor = null;
            self.status_message = "Line deleted";
            return;
        }

        if (line_end == line_start) return; // Empty buffer

        const len = line_end - line_start;
        const deleted = try self.allocator.alloc(u8, len);
        defer self.allocator.free(deleted);
        for (0..len) |i| {
            deleted[i] = d.buffer.get(line_start + i);
        }
        try d.history.record(.delete, line_start, deleted);
        d.buffer.delete(line_start, line_end);
        d.cursor_pos = @min(line_start, d.buffer.len());
        d.dirty = true;
        d.selection_anchor = null;
        self.status_message = "Line deleted";
    }

    /// Duplicate the current line
    fn duplicateLine(self: *Self) !void {
        const d = self.doc();
        const line_start = d.buffer.findLineStart(d.cursor_pos);
        const line_end = d.buffer.findLineEnd(d.cursor_pos);
        const line_len = line_end - line_start;

        // Copy the line content
        const line_content = try self.allocator.alloc(u8, line_len + 1); // +1 for newline
        defer self.allocator.free(line_content);
        line_content[0] = '\n';
        for (0..line_len) |i| {
            line_content[i + 1] = d.buffer.get(line_start + i);
        }

        // Insert after the current line end
        try d.history.record(.insert, line_end, line_content);
        try d.buffer.insert(line_end, line_content);
        d.cursor_pos = line_end + 1; // Move to start of new line
        d.dirty = true;
        self.status_message = "Line duplicated";
    }

    /// Render the editor to screen
    pub fn render(self: *Self) !void {
        // Check for resize
        const size = try self.terminal.getSize();
        if (size.cols != self.screen_width or size.rows != self.screen_height) {
            self.screen_width = size.cols;
            self.screen_height = size.rows;
            try self.framebuffer.resize(size.cols, size.rows);
        }

        self.framebuffer.clear();

        // Calculate how many rows are reserved for UI elements
        const menu_rows: u16 = if (self.mode == .menu) 1 else 0;
        const dialog_rows: u16 = switch (self.mode) {
            .search, .goto_line => 1,
            .replace => 2,
            else => 0,
        };
        _ = menu_rows; // Menu bar drawn on top, doesn't reduce content

        // Calculate cursor's line for scroll adjustment
        const cursor_line = self.doc().buffer.getLineNumber(self.doc().cursor_pos);
        const tab_bar_offset_render: u16 = if (self.documents.items.len > 1) 1 else 0;

        if (!self.word_wrap) {
            const reserved = 1 + dialog_rows; // status bar + dialog rows
            const visible_lines = if (self.screen_height > reserved + 1) self.screen_height - reserved - 1 else 1;

            // Adjust scroll to keep cursor visible
            if (cursor_line < self.doc().scroll_row) {
                self.doc().scroll_row = cursor_line;
            } else if (cursor_line >= self.doc().scroll_row + visible_lines) {
                self.doc().scroll_row = cursor_line - visible_lines + 1;
            }
        } else {
            // Word wrap: use visual row counting for scroll adjustment
            const reserved = 1 + dialog_rows;
            const visible_rows = if (self.screen_height > reserved + tab_bar_offset_render) self.screen_height - reserved - tab_bar_offset_render else 1;
            const cursor_screen = self.bufferPosToScreenRow(self.doc().cursor_pos);
            if (cursor_screen) |screen_row_val| {
                _ = screen_row_val;
            }
            // Simple fallback: ensure cursor line is in scroll range
            if (cursor_line < self.doc().scroll_row) {
                self.doc().scroll_row = cursor_line;
            }
            // For word wrap, we need to check if cursor is off screen by re-checking
            // after initial scroll: iterate visual rows to see if cursor is visible
            const text_start: u16 = if (self.show_line_numbers) self.gutter_width else 0;
            const text_width = if (self.screen_width > text_start) self.screen_width - text_start else 1;
            var attempts: usize = 0;
            while (attempts < 100) : (attempts += 1) {
                const vis = self.countVisualRowsToPos(self.doc().cursor_pos, text_width);
                if (vis) |vr| {
                    if (vr >= visible_rows) {
                        self.doc().scroll_row += 1;
                    } else break;
                } else break;
            }
        }

        // Draw tab bar if multiple documents open
        if (self.documents.items.len > 1) {
            self.drawTabBar();
        }

        // Draw text content
        if (self.word_wrap) {
            self.drawContentWrapped();
        } else {
            self.drawContent();
        }

        // Draw status bar
        self.drawStatusBar();

        // Draw dialog/menu overlays
        switch (self.mode) {
            .search => self.drawSearchBar(),
            .replace => self.drawReplaceBar(),
            .goto_line => self.drawGotoLineBar(),
            .menu => self.drawMenuBar(),
            .file_picker => self.drawFilePicker(),
            .normal => {},
        }

        // Position cursor
        switch (self.mode) {
            .search => {
                // Cursor in search input field
                const dialog_row = self.screen_height - 2; // Above status bar
                self.framebuffer.cursor_x = @intCast(@min(8 + self.search_query_len, self.screen_width - 1));
                self.framebuffer.cursor_y = dialog_row;
                self.framebuffer.cursor_visible = true;
            },
            .replace => {
                const base_row = self.screen_height - 3; // Two rows above status bar
                if (self.replace_active_field == .find) {
                    self.framebuffer.cursor_x = @intCast(@min(8 + self.search_query_len, self.screen_width - 1));
                    self.framebuffer.cursor_y = base_row;
                } else {
                    self.framebuffer.cursor_x = @intCast(@min(11 + self.replace_text_len, self.screen_width - 1));
                    self.framebuffer.cursor_y = base_row + 1;
                }
                self.framebuffer.cursor_visible = true;
            },
            .goto_line => {
                const dialog_row = self.screen_height - 2;
                self.framebuffer.cursor_x = @intCast(@min(10 + self.goto_line_len, self.screen_width - 1));
                self.framebuffer.cursor_y = dialog_row;
                self.framebuffer.cursor_visible = true;
            },
            .menu, .file_picker => {
                self.framebuffer.cursor_visible = false;
            },
            .normal => {
                const text_start_n: u16 = if (self.show_line_numbers) self.gutter_width else 0;
                const tab_bar_offset_n: u16 = if (self.documents.items.len > 1) 1 else 0;

                if (self.word_wrap) {
                    // Word wrap: compute visual screen position
                    const text_width_n = if (self.screen_width > text_start_n) self.screen_width - text_start_n else 1;
                    const screen_pos = self.bufferPosToWrappedScreen(self.doc().cursor_pos, text_width_n);
                    self.framebuffer.cursor_x = text_start_n + screen_pos.col;
                    self.framebuffer.cursor_y = tab_bar_offset_n + screen_pos.row;
                    self.framebuffer.cursor_visible = true;
                } else {
                    // Normal cursor in text - use display column for Unicode-aware positioning
                    const cursor_display_col = self.doc().buffer.getDisplayColumn(self.doc().cursor_pos);
                    const cursor_screen_row = cursor_line - self.doc().scroll_row + tab_bar_offset_n;

                    self.framebuffer.cursor_x = text_start_n + @as(u16, @intCast(@min(cursor_display_col, self.screen_width - text_start_n - 1)));
                    self.framebuffer.cursor_y = @intCast(cursor_screen_row);
                    self.framebuffer.cursor_visible = true;
                }
            },
        }

        try self.framebuffer.render(self.terminal);
    }

    fn drawContent(self: *Self) void {
        var line_num: usize = 0;
        var pos: usize = 0;

        // Get selection range for highlighting
        const selection = self.getSelectionRange();

        // Skip lines before scroll_row
        while (line_num < self.doc().scroll_row and pos < self.doc().buffer.len()) {
            if (self.doc().buffer.get(pos) == '\n') {
                line_num += 1;
            }
            pos += 1;
        }

        // Calculate text area start (after gutter)
        const text_start: u16 = if (self.show_line_numbers) self.gutter_width else 0;
        const text_width = if (self.screen_width > text_start) self.screen_width - text_start else 1;

        // Draw visible lines
        const tab_bar_offset: u16 = if (self.documents.items.len > 1) 1 else 0;
        var screen_row: u16 = tab_bar_offset;
        var col: u16 = 0;
        const max_row = if (self.screen_height > 1) self.screen_height - 1 else 1; // Leave room for status
        var current_display_line = self.doc().scroll_row;

        // Draw first line number
        if (self.show_line_numbers and screen_row < max_row) {
            self.drawLineNumber(screen_row, current_display_line + 1);
        }

        while (pos < self.doc().buffer.len() and screen_row < max_row) {
            const c = self.doc().buffer.get(pos);

            // Check if this position is selected or is a search match
            const is_selected = if (selection) |sel| pos >= sel.start and pos < sel.end else false;
            const is_current_match = self.isCurrentMatch(pos);
            const is_match = self.isSearchMatch(pos);
            const fg: Color = if (is_selected) Color.black else if (is_current_match) Color.black else if (is_match) Color.black else .default;
            const bg: Color = if (is_selected) Color.cyan else if (is_current_match) Color.yellow else if (is_match) Color{ .indexed = 3 } else .default;

            if (c == '\n') {
                screen_row += 1;
                col = 0;
                current_display_line += 1;
                // Draw line number for new line
                if (self.show_line_numbers and screen_row < max_row) {
                    self.drawLineNumber(screen_row, current_display_line + 1);
                }
                pos += 1;
            } else if (c == '\t') {
                // Render tab as spaces
                const tab_width: u16 = 4;
                const spaces = tab_width - (col % tab_width);
                var i: u16 = 0;
                while (i < spaces and col < text_width) : (i += 1) {
                    self.framebuffer.setCell(text_start + col, screen_row, .{ .char = ' ', .fg = fg, .bg = bg });
                    col += 1;
                }
                pos += 1;
            } else if (c >= 0x80) {
                // Multi-byte UTF-8 character
                const decoded = self.doc().buffer.getCodepoint(pos);
                const width = unicode_width.codePointWidth(decoded.cp);
                if (width == 0) {
                    // Zero-width (combining mark etc.) - skip display
                    pos += decoded.len;
                } else if (width == 2) {
                    // Wide character (CJK, emoji)
                    if (col + 2 <= text_width) {
                        self.framebuffer.setCell(text_start + col, screen_row, .{ .char = decoded.cp, .fg = fg, .bg = bg });
                        // Fill second cell with a space placeholder (wide char occupies 2 cols)
                        self.framebuffer.setCell(text_start + col + 1, screen_row, .{ .char = ' ', .fg = fg, .bg = bg });
                        col += 2;
                    }
                    pos += decoded.len;
                } else {
                    // Normal width non-ASCII (e.g., accented Latin)
                    if (col < text_width) {
                        self.framebuffer.setCell(text_start + col, screen_row, .{ .char = decoded.cp, .fg = fg, .bg = bg });
                        col += 1;
                    }
                    pos += decoded.len;
                }
            } else if (c >= 32 and c < 127) {
                if (col < text_width) {
                    self.framebuffer.setCell(text_start + col, screen_row, .{ .char = c, .fg = fg, .bg = bg });
                    col += 1;
                }
                pos += 1;
            } else if (c < 32) {
                // Control character - show as ^X
                if (col + 1 < text_width) {
                    self.framebuffer.setCell(text_start + col, screen_row, .{ .char = '^', .fg = fg, .bg = bg });
                    self.framebuffer.setCell(text_start + col + 1, screen_row, .{ .char = '@' + c, .fg = fg, .bg = bg });
                    col += 2;
                }
                pos += 1;
            } else {
                pos += 1;
            }
        }

        // Draw tildes for empty lines (like vim)
        screen_row += 1;
        while (screen_row < max_row) : (screen_row += 1) {
            self.framebuffer.setCell(text_start, screen_row, .{
                .char = '~',
                .fg = Color.bright_black,
            });
        }
    }

    fn drawContentWrapped(self: *Self) void {
        var line_num: usize = 0;
        var pos: usize = 0;

        const selection = self.getSelectionRange();

        // Skip lines before scroll_row
        while (line_num < self.doc().scroll_row and pos < self.doc().buffer.len()) {
            if (self.doc().buffer.get(pos) == '\n') {
                line_num += 1;
            }
            pos += 1;
        }

        const text_start: u16 = if (self.show_line_numbers) self.gutter_width else 0;
        const text_width = if (self.screen_width > text_start) self.screen_width - text_start else 1;

        const tab_bar_offset: u16 = if (self.documents.items.len > 1) 1 else 0;
        var screen_row: u16 = tab_bar_offset;
        var col: u16 = 0;
        const max_row = if (self.screen_height > 1) self.screen_height - 1 else 1;
        var current_display_line = self.doc().scroll_row;

        // Draw first line number
        if (self.show_line_numbers and screen_row < max_row) {
            self.drawLineNumber(screen_row, current_display_line + 1);
        }

        while (pos < self.doc().buffer.len() and screen_row < max_row) {
            const c = self.doc().buffer.get(pos);

            const is_selected = if (selection) |sel| pos >= sel.start and pos < sel.end else false;
            const is_current_match = self.isCurrentMatch(pos);
            const is_match = self.isSearchMatch(pos);
            const fg: Color = if (is_selected) Color.black else if (is_current_match) Color.black else if (is_match) Color.black else .default;
            const bg: Color = if (is_selected) Color.cyan else if (is_current_match) Color.yellow else if (is_match) Color{ .indexed = 3 } else .default;

            if (c == '\n') {
                screen_row += 1;
                col = 0;
                current_display_line += 1;
                if (self.show_line_numbers and screen_row < max_row) {
                    self.drawLineNumber(screen_row, current_display_line + 1);
                }
                pos += 1;
            } else if (c == '\t') {
                const tab_w: u16 = 4;
                const spaces = tab_w - (col % tab_w);
                var i: u16 = 0;
                while (i < spaces) : (i += 1) {
                    if (col >= text_width) {
                        // Wrap
                        screen_row += 1;
                        col = 0;
                        if (screen_row >= max_row) break;
                    }
                    self.framebuffer.setCell(text_start + col, screen_row, .{ .char = ' ', .fg = fg, .bg = bg });
                    col += 1;
                }
                pos += 1;
            } else if (c >= 0x80) {
                const decoded = self.doc().buffer.getCodepoint(pos);
                const width: u16 = @intCast(unicode_width.codePointWidth(decoded.cp));
                if (width == 0) {
                    pos += decoded.len;
                    continue;
                }
                if (col + width > text_width) {
                    screen_row += 1;
                    col = 0;
                    if (screen_row >= max_row) break;
                }
                self.framebuffer.setCell(text_start + col, screen_row, .{ .char = decoded.cp, .fg = fg, .bg = bg });
                if (width == 2 and col + 1 < text_width) {
                    self.framebuffer.setCell(text_start + col + 1, screen_row, .{ .char = ' ', .fg = fg, .bg = bg });
                }
                col += width;
                pos += decoded.len;
            } else if (c >= 32 and c < 127) {
                if (col >= text_width) {
                    screen_row += 1;
                    col = 0;
                    if (screen_row >= max_row) break;
                }
                self.framebuffer.setCell(text_start + col, screen_row, .{ .char = c, .fg = fg, .bg = bg });
                col += 1;
                pos += 1;
            } else {
                pos += 1;
            }
        }
        // Draw tildes for empty lines
        screen_row += 1;
        while (screen_row < max_row) : (screen_row += 1) {
            self.framebuffer.setCell(text_start, screen_row, .{
                .char = '~',
                .fg = Color.bright_black,
            });
        }
    }

    /// Count visual rows from scroll_row to buffer position (for word wrap scroll adjustment)
    fn countVisualRowsToPos(self: *Self, target_pos: usize, text_width: u16) ?u16 {
        var pos: usize = 0;
        var line_num: usize = 0;

        // Skip to scroll_row
        while (line_num < self.doc().scroll_row and pos < self.doc().buffer.len()) {
            if (self.doc().buffer.get(pos) == '\n') line_num += 1;
            pos += 1;
        }

        var visual_row: u16 = 0;
        var col: u16 = 0;

        while (pos < self.doc().buffer.len() and pos < target_pos) {
            const c = self.doc().buffer.get(pos);
            if (c == '\n') {
                visual_row += 1;
                col = 0;
                pos += 1;
            } else if (c == '\t') {
                const spaces: u16 = 4 - (col % 4);
                col += spaces;
                if (col >= text_width) {
                    visual_row += 1;
                    col = col - text_width;
                }
                pos += 1;
            } else if (c >= 0x80) {
                const decoded = self.doc().buffer.getCodepoint(pos);
                const w: u16 = @intCast(unicode_width.codePointWidth(decoded.cp));
                if (col + w > text_width) {
                    visual_row += 1;
                    col = 0;
                }
                col += w;
                pos += decoded.len;
            } else {
                col += 1;
                if (col >= text_width) {
                    visual_row += 1;
                    col = 0;
                }
                pos += 1;
            }
        }

        return visual_row;
    }

    /// Get visual screen row for a buffer position (for word wrap cursor positioning)
    fn bufferPosToScreenRow(self: *Self, target_pos: usize) ?u16 {
        const text_start: u16 = if (self.show_line_numbers) self.gutter_width else 0;
        const text_width = if (self.screen_width > text_start) self.screen_width - text_start else 1;
        return self.countVisualRowsToPos(target_pos, text_width);
    }

    /// Compute the visual (row, col) of cursor for word-wrapped display
    const ScreenPos = struct { row: u16, col: u16 };

    fn bufferPosToWrappedScreen(self: *Self, target_pos: usize, text_width: u16) ScreenPos {
        var pos: usize = 0;
        var line_num: usize = 0;

        // Skip to scroll_row
        while (line_num < self.doc().scroll_row and pos < self.doc().buffer.len()) {
            if (self.doc().buffer.get(pos) == '\n') line_num += 1;
            pos += 1;
        }

        var visual_row: u16 = 0;
        var col: u16 = 0;

        while (pos < self.doc().buffer.len() and pos < target_pos) {
            const c = self.doc().buffer.get(pos);
            if (c == '\n') {
                visual_row += 1;
                col = 0;
                pos += 1;
            } else if (c == '\t') {
                const spaces: u16 = 4 - (col % 4);
                var s: u16 = 0;
                while (s < spaces) : (s += 1) {
                    col += 1;
                    if (col >= text_width) {
                        visual_row += 1;
                        col = 0;
                    }
                }
                pos += 1;
            } else if (c >= 0x80) {
                const decoded = self.doc().buffer.getCodepoint(pos);
                const w: u16 = @intCast(unicode_width.codePointWidth(decoded.cp));
                if (col + w > text_width) {
                    visual_row += 1;
                    col = 0;
                }
                col += w;
                pos += decoded.len;
            } else {
                col += 1;
                if (col >= text_width) {
                    visual_row += 1;
                    col = 0;
                }
                pos += 1;
            }
        }

        return .{ .row = visual_row, .col = col };
    }

    fn drawLineNumber(self: *Self, screen_row: u16, line_num: usize) void {
        var buf: [16]u8 = undefined;
        const num_str = std.fmt.bufPrint(&buf, "{d:>4} ", .{line_num}) catch return;

        const cursor_line = self.doc().buffer.getLineNumber(self.doc().cursor_pos) + 1;
        const is_current = line_num == cursor_line;

        const fg: Color = if (is_current) Color.white else Color.bright_black;

        for (num_str, 0..) |c, i| {
            if (i >= self.gutter_width) break;
            self.framebuffer.setCell(@intCast(i), screen_row, .{
                .char = c,
                .fg = fg,
            });
        }
    }

    fn drawStatusBar(self: *Self) void {
        const status_row = self.screen_height - 1;

        // Fill status bar background
        self.framebuffer.fillRect(0, status_row, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.black,
            .bg = Color.white,
        });

        // Left side: filename and modified indicator
        var left_buf: [256]u8 = undefined;
        const filename = if (self.doc().file_path) |p| std.fs.path.basename(p) else "[No Name]";
        const modified = if (self.doc().dirty) " [+]" else "";
        const left_text = std.fmt.bufPrint(&left_buf, " {s}{s}", .{ filename, modified }) catch "";
        self.framebuffer.putString(0, status_row, left_text, Color.black, Color.white);

        // Right side: cursor position
        var right_buf: [64]u8 = undefined;
        const line = self.doc().buffer.getLineNumber(self.doc().cursor_pos) + 1;
        const col = self.doc().buffer.getColumn(self.doc().cursor_pos) + 1;
        const right_text = std.fmt.bufPrint(&right_buf, "Ln {d}, Col {d} ", .{ line, col }) catch "";

        const right_start = if (self.screen_width > right_text.len) self.screen_width - @as(u16, @intCast(right_text.len)) else 0;
        self.framebuffer.putString(right_start, status_row, right_text, Color.black, Color.white);

        // Show status message or mode hints
        if (self.mode != .normal) {
            const hint = switch (self.mode) {
                .search => "F3:Next  Shift+F3:Prev  Enter:Confirm  Esc:Cancel",
                .replace => "Tab:Switch  Enter:Replace  Ctrl+A:All  Esc:Cancel",
                .goto_line => "Enter:Go  Esc:Cancel",
                .menu => "Arrows:Navigate  Enter:Select  Esc:Close",
                .file_picker => "Up/Down:Select  Enter:Open  Esc:Cancel  Type to filter",
                .normal => "",
            };
            const hint_start = @as(u16, @intCast(left_text.len + 2));
            if (hint_start + hint.len < right_start) {
                self.framebuffer.putString(hint_start, status_row, hint, Color.black, Color.white);
            }
        } else if (self.status_message) |msg| {
            const msg_start = @as(u16, @intCast(left_text.len + 2));
            if (msg_start + msg.len < right_start) {
                self.framebuffer.putString(msg_start, status_row, msg, Color.black, Color.white);
            }
            self.status_message = null; // Clear after showing
        }
    }

    fn drawSearchBar(self: *Self) void {
        const row = self.screen_height - 2; // Above status bar

        // Fill background
        self.framebuffer.fillRect(0, row, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.white,
            .bg = Color.blue,
        });

        // "Find: " label
        self.framebuffer.putString(1, row, "Find: ", Color.bright_white, Color.blue);

        // Search query
        const query = self.search_query[0..self.search_query_len];
        self.framebuffer.putString(8, row, query, Color.white, Color{ .indexed = 4 });

        // Match count on right side
        if (self.search_matches.items.len > 0) {
            var count_buf: [32]u8 = undefined;
            const count_str = std.fmt.bufPrint(&count_buf, " {d}/{d} ", .{ self.search_current + 1, self.search_matches.items.len }) catch "";
            const count_start = if (self.screen_width > count_str.len) self.screen_width - @as(u16, @intCast(count_str.len)) else 0;
            self.framebuffer.putString(count_start, row, count_str, Color.bright_white, Color.blue);
        } else if (self.search_query_len > 0) {
            const no_match = " No matches ";
            const nm_start = if (self.screen_width > no_match.len) self.screen_width - @as(u16, @intCast(no_match.len)) else 0;
            self.framebuffer.putString(nm_start, row, no_match, Color.red, Color.blue);
        }
    }

    fn drawReplaceBar(self: *Self) void {
        const find_row = self.screen_height - 3; // Two rows above status bar
        const repl_row = self.screen_height - 2;

        // Find row
        const find_bg: Color = if (self.replace_active_field == .find) Color.blue else Color{ .indexed = 4 };
        self.framebuffer.fillRect(0, find_row, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.white,
            .bg = find_bg,
        });
        self.framebuffer.putString(1, find_row, "Find: ", Color.bright_white, find_bg);
        const query = self.search_query[0..self.search_query_len];
        self.framebuffer.putString(8, find_row, query, Color.white, find_bg);

        // Match count
        if (self.search_matches.items.len > 0) {
            var count_buf: [32]u8 = undefined;
            const count_str = std.fmt.bufPrint(&count_buf, " {d}/{d} ", .{ self.search_current + 1, self.search_matches.items.len }) catch "";
            const count_start = if (self.screen_width > count_str.len) self.screen_width - @as(u16, @intCast(count_str.len)) else 0;
            self.framebuffer.putString(count_start, find_row, count_str, Color.bright_white, find_bg);
        }

        // Replace row
        const repl_bg: Color = if (self.replace_active_field == .replace) Color.blue else Color{ .indexed = 4 };
        self.framebuffer.fillRect(0, repl_row, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.white,
            .bg = repl_bg,
        });
        self.framebuffer.putString(1, repl_row, "Replace: ", Color.bright_white, repl_bg);
        const repl_text = self.replace_text[0..self.replace_text_len];
        self.framebuffer.putString(11, repl_row, repl_text, Color.white, repl_bg);
    }

    fn drawGotoLineBar(self: *Self) void {
        const row = self.screen_height - 2;

        self.framebuffer.fillRect(0, row, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.white,
            .bg = Color.blue,
        });

        self.framebuffer.putString(1, row, "Go to: ", Color.bright_white, Color.blue);
        const line_str = self.goto_line_buf[0..self.goto_line_len];
        self.framebuffer.putString(10, row, line_str, Color.white, Color.blue);
    }

    fn drawTabBar(self: *Self) void {
        // Tab bar at top row (row 0)
        self.framebuffer.fillRect(0, 0, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.white,
            .bg = Color.bright_black,
        });

        var x: u16 = 0;
        for (self.documents.items, 0..) |*d, i| {
            const is_active = (i == self.active_doc);
            const fg: Color = if (is_active) Color.black else Color.white;
            const bg: Color = if (is_active) Color.white else Color.bright_black;

            const name = d.getName();
            const dirty_indicator: []const u8 = if (d.dirty) "*" else "";

            // Draw tab: " name* "
            if (x < self.screen_width) {
                self.framebuffer.setCell(x, 0, .{ .char = ' ', .fg = fg, .bg = bg });
                x += 1;
            }
            self.framebuffer.putString(x, 0, name, fg, bg);
            x += @intCast(@min(name.len, self.screen_width - x));
            if (dirty_indicator.len > 0 and x < self.screen_width) {
                self.framebuffer.setCell(x, 0, .{ .char = '*', .fg = fg, .bg = bg });
                x += 1;
            }
            if (x < self.screen_width) {
                self.framebuffer.setCell(x, 0, .{ .char = ' ', .fg = fg, .bg = bg });
                x += 1;
            }

            // Separator
            if (x < self.screen_width and i + 1 < self.documents.items.len) {
                self.framebuffer.setCell(x, 0, .{ .char = '|', .fg = Color.bright_black, .bg = Color.bright_black });
                x += 1;
            }
        }
    }

    // ===== File Picker =====

    fn freePickerEntries(self: *Self) void {
        for (self.file_picker_entries.items) |entry| {
            self.allocator.free(entry.name);
        }
        self.file_picker_entries.clearRetainingCapacity();
        self.file_picker_filtered.clearRetainingCapacity();
    }

    fn enterFilePickerMode(self: *Self) !void {
        self.mode = .file_picker;
        self.file_picker_selected = 0;
        self.file_picker_scroll = 0;
        self.file_picker_filter_len = 0;

        // Get current working directory
        var path_buf: [1024]u8 = undefined;
        const cwd = std.fs.cwd().realpath(".", &path_buf) catch {
            self.mode = .normal;
            self.status_message = "Cannot read directory";
            return;
        };
        @memcpy(self.file_picker_path[0..cwd.len], cwd);
        self.file_picker_path_len = cwd.len;

        try self.scanDirectory();
    }

    fn scanDirectory(self: *Self) !void {
        self.freePickerEntries();

        const path = self.file_picker_path[0..self.file_picker_path_len];
        var dir = std.fs.openDirAbsolute(path, .{ .iterate = true }) catch {
            self.status_message = "Cannot open directory";
            return;
        };
        defer dir.close();

        // Add parent directory entry
        {
            const name = try self.allocator.dupe(u8, "..");
            try self.file_picker_entries.append(.{ .name = name, .is_dir = true });
        }

        var iter = dir.iterate();
        while (iter.next() catch null) |entry| {
            // Skip hidden files
            if (entry.name.len > 0 and entry.name[0] == '.') continue;

            const name = try self.allocator.dupe(u8, entry.name);
            const is_dir = entry.kind == .directory;
            try self.file_picker_entries.append(.{ .name = name, .is_dir = is_dir });
        }

        // Sort: directories first, then alphabetical
        std.mem.sort(DirEntry, self.file_picker_entries.items, {}, struct {
            fn lessThan(_: void, a: DirEntry, b: DirEntry) bool {
                // ".." always first
                if (std.mem.eql(u8, a.name, "..")) return true;
                if (std.mem.eql(u8, b.name, "..")) return false;
                // Dirs before files
                if (a.is_dir and !b.is_dir) return true;
                if (!a.is_dir and b.is_dir) return false;
                // Alphabetical
                return std.mem.lessThan(u8, a.name, b.name);
            }
        }.lessThan);

        self.updatePickerFilter();
    }

    fn updatePickerFilter(self: *Self) void {
        self.file_picker_filtered.clearRetainingCapacity();
        const filter = self.file_picker_filter[0..self.file_picker_filter_len];

        for (self.file_picker_entries.items, 0..) |entry, i| {
            if (filter.len == 0 or std.mem.eql(u8, entry.name, "..") or self.nameMatchesFilter(entry.name, filter)) {
                self.file_picker_filtered.append(i) catch break;
            }
        }

        // Reset selection
        self.file_picker_selected = 0;
        self.file_picker_scroll = 0;
    }

    fn nameMatchesFilter(self: *Self, name: []const u8, filter: []const u8) bool {
        _ = self;
        // Case-insensitive substring match
        if (filter.len > name.len) return false;
        for (0..name.len - filter.len + 1) |i| {
            var matched = true;
            for (filter, 0..) |fc, j| {
                const nc = name[i + j];
                const fc_lower = if (fc >= 'A' and fc <= 'Z') fc + 32 else fc;
                const nc_lower = if (nc >= 'A' and nc <= 'Z') nc + 32 else nc;
                if (fc_lower != nc_lower) {
                    matched = false;
                    break;
                }
            }
            if (matched) return true;
        }
        return false;
    }

    fn processFilePickerKey(self: *Self, key: Key) !void {
        if (key.code == .escape) {
            self.mode = .normal;
            self.status_message = "Cancelled";
            return;
        }

        if (key.code == .up) {
            if (self.file_picker_selected > 0) {
                self.file_picker_selected -= 1;
                if (self.file_picker_selected < self.file_picker_scroll) {
                    self.file_picker_scroll = self.file_picker_selected;
                }
            }
            return;
        }

        if (key.code == .down) {
            if (self.file_picker_filtered.items.len > 0 and self.file_picker_selected < self.file_picker_filtered.items.len - 1) {
                self.file_picker_selected += 1;
            }
            return;
        }

        if (key.code == .enter) {
            if (self.file_picker_filtered.items.len == 0) return;

            const entry_idx = self.file_picker_filtered.items[self.file_picker_selected];
            const entry = self.file_picker_entries.items[entry_idx];

            if (entry.is_dir) {
                // Navigate into directory
                const current = self.file_picker_path[0..self.file_picker_path_len];
                var new_path_buf: [1024]u8 = undefined;

                if (std.mem.eql(u8, entry.name, "..")) {
                    // Go up
                    if (std.fs.path.dirname(current)) |parent| {
                        @memcpy(new_path_buf[0..parent.len], parent);
                        @memcpy(self.file_picker_path[0..parent.len], parent);
                        self.file_picker_path_len = parent.len;
                    }
                } else {
                    // Go into subdirectory
                    const sep = "/";
                    const new_len = current.len + sep.len + entry.name.len;
                    if (new_len < self.file_picker_path.len) {
                        @memcpy(new_path_buf[0..current.len], current);
                        @memcpy(new_path_buf[current.len..current.len + sep.len], sep);
                        @memcpy(new_path_buf[current.len + sep.len .. new_len], entry.name);
                        @memcpy(self.file_picker_path[0..new_len], new_path_buf[0..new_len]);
                        self.file_picker_path_len = new_len;
                    }
                }

                self.file_picker_filter_len = 0;
                try self.scanDirectory();
            } else {
                // Open file
                const current = self.file_picker_path[0..self.file_picker_path_len];
                const sep = "/";
                const full_len = current.len + sep.len + entry.name.len;
                var full_path_buf: [1280]u8 = undefined;
                @memcpy(full_path_buf[0..current.len], current);
                @memcpy(full_path_buf[current.len..current.len + sep.len], sep);
                @memcpy(full_path_buf[current.len + sep.len .. full_len], entry.name);

                self.mode = .normal;
                try self.openFile(full_path_buf[0..full_len]);
            }
            return;
        }

        if (key.code == .backspace) {
            if (self.file_picker_filter_len > 0) {
                self.file_picker_filter_len -= 1;
                self.updatePickerFilter();
            }
            return;
        }

        // Type to filter
        switch (key.code) {
            .char => |c| {
                if (c >= 32 and c < 127 and self.file_picker_filter_len < self.file_picker_filter.len) {
                    self.file_picker_filter[self.file_picker_filter_len] = @intCast(c);
                    self.file_picker_filter_len += 1;
                    self.updatePickerFilter();
                }
            },
            else => {},
        }
    }

    fn drawFilePicker(self: *Self) void {
        // Centered dialog box
        const dialog_width: u16 = @min(60, self.screen_width -| 4);
        const dialog_height: u16 = @min(20, self.screen_height -| 4);
        const x0: u16 = (self.screen_width -| dialog_width) / 2;
        const y0: u16 = (self.screen_height -| dialog_height) / 2;

        // Background fill
        self.framebuffer.fillRect(x0, y0, dialog_width, dialog_height, .{
            .char = ' ',
            .fg = Color.white,
            .bg = Color{ .indexed = 4 }, // dark blue
        });

        // Title bar
        self.framebuffer.fillRect(x0, y0, dialog_width, 1, .{
            .char = ' ',
            .fg = Color.black,
            .bg = Color.white,
        });
        self.framebuffer.putString(x0 + 1, y0, "Open File", Color.black, Color.white);

        // Path display
        const path = self.file_picker_path[0..self.file_picker_path_len];
        const display_path = if (path.len > dialog_width - 2)
            path[path.len - (dialog_width - 2) ..]
        else
            path;
        self.framebuffer.putString(x0 + 1, y0 + 1, display_path, Color.bright_white, Color{ .indexed = 4 });

        // Filter bar
        self.framebuffer.fillRect(x0, y0 + 2, dialog_width, 1, .{
            .char = ' ',
            .fg = Color.white,
            .bg = Color.blue,
        });
        self.framebuffer.putString(x0 + 1, y0 + 2, "Filter: ", Color.bright_white, Color.blue);
        if (self.file_picker_filter_len > 0) {
            const filter_text = self.file_picker_filter[0..self.file_picker_filter_len];
            self.framebuffer.putString(x0 + 9, y0 + 2, filter_text, Color.white, Color.blue);
        }

        // File listing
        const list_start_y = y0 + 3;
        const list_height = if (dialog_height > 4) dialog_height - 4 else 1;

        // Adjust scroll
        if (self.file_picker_selected >= self.file_picker_scroll + list_height) {
            self.file_picker_scroll = self.file_picker_selected - list_height + 1;
        }
        if (self.file_picker_selected < self.file_picker_scroll) {
            self.file_picker_scroll = self.file_picker_selected;
        }

        var row: u16 = 0;
        var idx = self.file_picker_scroll;
        while (row < list_height and idx < self.file_picker_filtered.items.len) : ({
            row += 1;
            idx += 1;
        }) {
            const entry_idx = self.file_picker_filtered.items[idx];
            const entry = self.file_picker_entries.items[entry_idx];
            const is_selected = (idx == self.file_picker_selected);

            const fg: Color = if (is_selected) Color.black else if (entry.is_dir) Color.cyan else Color.white;
            const bg: Color = if (is_selected) Color.white else Color{ .indexed = 4 };

            self.framebuffer.fillRect(x0, list_start_y + row, dialog_width, 1, .{
                .char = ' ',
                .fg = fg,
                .bg = bg,
            });

            // Icon
            const icon: []const u8 = if (entry.is_dir) "[DIR] " else "      ";
            self.framebuffer.putString(x0 + 1, list_start_y + row, icon, fg, bg);

            // Name (truncate if needed)
            const max_name_len = dialog_width -| 8;
            const display_name = if (entry.name.len > max_name_len)
                entry.name[0..max_name_len]
            else
                entry.name;
            self.framebuffer.putString(x0 + 7, list_start_y + row, display_name, fg, bg);
        }

        // Footer with count
        const footer_y = y0 + dialog_height - 1;
        self.framebuffer.fillRect(x0, footer_y, dialog_width, 1, .{
            .char = ' ',
            .fg = Color.black,
            .bg = Color.white,
        });
        var count_buf: [32]u8 = undefined;
        const count_str = std.fmt.bufPrint(&count_buf, " {d} items ", .{self.file_picker_filtered.items.len}) catch "";
        self.framebuffer.putString(x0 + 1, footer_y, count_str, Color.black, Color.white);
    }

    fn drawMenuBar(self: *Self) void {
        // Menu bar at top row
        self.framebuffer.fillRect(0, 0, self.screen_width, 1, .{
            .char = ' ',
            .fg = Color.black,
            .bg = Color.white,
        });

        const menus = [_][]const u8{ " File ", " Edit ", " Search " };
        var x: u16 = 0;
        for (menus, 0..) |label, i| {
            const is_active = (i == self.menu_active);
            const fg: Color = if (is_active) Color.white else Color.black;
            const bg: Color = if (is_active) Color.blue else Color.white;
            self.framebuffer.putString(x, 0, label, fg, bg);
            x += @intCast(label.len);
        }

        // Draw dropdown if menu is open
        if (self.menu_open or self.mode == .menu) {
            self.drawMenuDropdown();
        }
    }

    fn drawMenuDropdown(self: *Self) void {
        const items = switch (self.menu_active) {
            0 => &[_][]const u8{ "Save       Ctrl+S", "Open            ", "Quit       Ctrl+Q" },
            1 => &[_][]const u8{ "Undo       Ctrl+Z", "Redo       Ctrl+Y", "Cut        Ctrl+X", "Paste      Ctrl+V" },
            2 => &[_][]const u8{ "Find       Ctrl+F", "Replace    Ctrl+H", "Go to Line Ctrl+G" },
            else => return,
        };

        // Calculate dropdown position
        const menu_positions = [_]u16{ 0, 6, 12 };
        const drop_x = menu_positions[self.menu_active];
        const drop_width: u16 = 20;

        // Draw border and items
        for (items, 0..) |item, i| {
            const row: u16 = @intCast(i + 1);
            const is_selected = (i == self.menu_item);
            const fg: Color = if (is_selected) Color.white else Color.black;
            const bg: Color = if (is_selected) Color.blue else Color.white;

            self.framebuffer.fillRect(drop_x, row, drop_width, 1, .{
                .char = ' ',
                .fg = fg,
                .bg = bg,
            });
            self.framebuffer.putString(drop_x + 1, row, item, fg, bg);
        }
    }
};
