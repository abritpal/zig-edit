const std = @import("std");

/// Key modifiers
pub const Modifiers = packed struct {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,

    pub fn none() Modifiers {
        return .{};
    }

    pub fn withCtrl() Modifiers {
        return .{ .ctrl = true };
    }

    pub fn withAlt() Modifiers {
        return .{ .alt = true };
    }

    pub fn eql(self: Modifiers, other: Modifiers) bool {
        return @as(u3, @bitCast(self)) == @as(u3, @bitCast(other));
    }
};

/// Key codes for special keys
pub const KeyCode = union(enum) {
    char: u21, // Unicode codepoint
    up,
    down,
    left,
    right,
    home,
    end,
    page_up,
    page_down,
    insert,
    delete,
    backspace,
    enter,
    tab,
    escape,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
};

/// A keyboard input event
pub const Key = struct {
    code: KeyCode,
    mods: Modifiers,

    pub fn char(c: u21) Key {
        return .{ .code = .{ .char = c }, .mods = .{} };
    }

    pub fn charMod(c: u21, mods: Modifiers) Key {
        return .{ .code = .{ .char = c }, .mods = mods };
    }

    pub fn special(code: KeyCode, mods: Modifiers) Key {
        return .{ .code = code, .mods = mods };
    }

    /// Check if this is Ctrl+<key>
    pub fn isCtrl(self: Key, c: u8) bool {
        if (!self.mods.ctrl) return false;
        return switch (self.code) {
            .char => |ch| ch == c or ch == c - 'a' + 1,
            else => false,
        };
    }
};

/// Mouse button
pub const MouseButton = enum { left, middle, right, none };

/// Mouse event kind
pub const MouseEventKind = enum { press, release, drag, scroll_up, scroll_down };

/// A mouse input event
pub const MouseEvent = struct {
    kind: MouseEventKind,
    button: MouseButton,
    x: u16,
    y: u16,
    mods: Modifiers,
};

/// An input event — either a key press or a mouse event
pub const InputEvent = union(enum) {
    key: Key,
    mouse: MouseEvent,
};

/// Input parser state machine
pub const InputParser = struct {
    state: State = .ground,
    buf: [32]u8 = undefined,
    buf_len: usize = 0,
    // UTF-8 state
    utf8_buf: [4]u8 = undefined,
    utf8_len: u3 = 0, // Expected total bytes
    utf8_pos: u3 = 0, // Bytes collected so far

    const State = enum {
        ground,
        escape,
        escape_bracket,
        escape_bracket_lt, // SGR mouse sequence: \x1b[<...
        escape_o,
        utf8, // Collecting multi-byte UTF-8 sequence
    };

    const Self = @This();

    /// Feed a byte and get an input event if complete
    pub fn feed(self: *Self, byte: u8) ?InputEvent {
        switch (self.state) {
            .ground => {
                if (byte == 0x1b) {
                    self.state = .escape;
                    self.buf_len = 0;
                    return null;
                } else if (byte < 32) {
                    // Control characters
                    return .{ .key = self.parseControl(byte) };
                } else if (byte == 127) {
                    return .{ .key = Key.special(.backspace, .{}) };
                } else if (byte >= 0xC0) {
                    // Start of multi-byte UTF-8 sequence
                    self.utf8_buf[0] = byte;
                    if (byte < 0xE0) {
                        self.utf8_len = 2;
                    } else if (byte < 0xF0) {
                        self.utf8_len = 3;
                    } else {
                        self.utf8_len = 4;
                    }
                    self.utf8_pos = 1;
                    self.state = .utf8;
                    return null;
                } else {
                    // Regular ASCII character
                    return .{ .key = Key.char(byte) };
                }
            },
            .utf8 => {
                // Collecting continuation bytes
                if (byte & 0xC0 == 0x80) {
                    self.utf8_buf[self.utf8_pos] = byte;
                    self.utf8_pos += 1;
                    if (self.utf8_pos >= self.utf8_len) {
                        // Complete UTF-8 sequence - decode codepoint
                        self.state = .ground;
                        const cp = decodeUtf8(self.utf8_buf[0..self.utf8_len]);
                        return .{ .key = Key.char(cp) };
                    }
                    return null;
                } else {
                    // Invalid continuation byte - emit replacement char and re-process
                    self.state = .ground;
                    // Feed the current byte back through ground state
                    return self.feed(byte) orelse .{ .key = Key.char(0xFFFD) };
                }
            },
            .escape => {
                if (byte == '[') {
                    self.state = .escape_bracket;
                    return null;
                } else if (byte == 'O') {
                    self.state = .escape_o;
                    return null;
                } else if (byte == 0x1b) {
                    // Double escape
                    return .{ .key = Key.special(.escape, .{}) };
                } else {
                    // Alt+key
                    self.state = .ground;
                    if (byte >= 'a' and byte <= 'z') {
                        return .{ .key = Key.charMod(byte, Modifiers.withAlt()) };
                    }
                    return .{ .key = Key.charMod(byte, Modifiers.withAlt()) };
                }
            },
            .escape_bracket => {
                return self.parseCSI(byte);
            },
            .escape_bracket_lt => {
                // SGR mouse sequence: accumulate digits and semicolons
                if ((byte >= '0' and byte <= '9') or byte == ';') {
                    if (self.buf_len < self.buf.len) {
                        self.buf[self.buf_len] = byte;
                        self.buf_len += 1;
                    }
                    return null;
                } else if (byte == 'M' or byte == 'm') {
                    self.state = .ground;
                    return self.parseSGRMouse(byte);
                } else {
                    self.state = .ground;
                    return null;
                }
            },
            .escape_o => {
                // SS3 sequences (F1-F4 on some terminals)
                self.state = .ground;
                const result: ?Key = switch (byte) {
                    'P' => Key.special(.f1, .{}),
                    'Q' => Key.special(.f2, .{}),
                    'R' => Key.special(.f3, .{}),
                    'S' => Key.special(.f4, .{}),
                    else => null,
                };
                if (result) |k| return .{ .key = k };
                return null;
            },
        }
    }

    fn parseControl(self: *Self, byte: u8) Key {
        _ = self;
        return switch (byte) {
            0 => Key.charMod(' ', Modifiers.withCtrl()), // Ctrl+Space
            9 => Key.special(.tab, .{}), // Tab (Ctrl+I)
            10, 13 => Key.special(.enter, .{}), // Enter/Return
            27 => Key.special(.escape, .{}), // Escape
            // Ctrl+A through Ctrl+H (1-8), Ctrl+K through Ctrl+L (11-12), Ctrl+N through Ctrl+Z (14-26)
            1...8, 11, 12, 14...26 => Key.charMod('a' + byte - 1, Modifiers.withCtrl()),
            else => Key.char(byte),
        };
    }

    fn parseCSI(self: *Self, byte: u8) ?InputEvent {
        // Check for SGR mouse prefix: \x1b[< at the start
        if (self.buf_len == 0 and byte == '<') {
            self.state = .escape_bracket_lt;
            return null;
        }

        // Accumulate parameters
        if ((byte >= '0' and byte <= '9') or byte == ';') {
            if (self.buf_len < self.buf.len) {
                self.buf[self.buf_len] = byte;
                self.buf_len += 1;
            }
            return null;
        }

        // End of CSI sequence
        self.state = .ground;
        const params = self.buf[0..self.buf_len];

        // Parse modifiers from params like "1;5" (Ctrl) or "1;2" (Shift)
        var mods = Modifiers{};
        if (std.mem.indexOf(u8, params, ";")) |semi_pos| {
            if (semi_pos + 1 < params.len) {
                const mod_num = std.fmt.parseInt(u8, params[semi_pos + 1 ..], 10) catch 1;
                // Standard xterm modifiers: 2=Shift, 3=Alt, 4=Shift+Alt, 5=Ctrl, etc.
                // Subtract 1 because xterm encoding is 1-indexed (modifier 2 = shift, not modifier 1)
                const mod_bits = mod_num -| 1; // Saturating subtract to handle mod_num=0
                mods.shift = (mod_bits & 1) != 0;
                mods.alt = (mod_bits & 2) != 0;
                mods.ctrl = (mod_bits & 4) != 0;
            }
        }

        const result: ?Key = switch (byte) {
            'A' => Key.special(.up, mods),
            'B' => Key.special(.down, mods),
            'C' => Key.special(.right, mods),
            'D' => Key.special(.left, mods),
            'H' => Key.special(.home, mods),
            'F' => Key.special(.end, mods),
            '~' => self.parseTildeSequence(params, mods),
            else => null,
        };
        if (result) |k| return .{ .key = k };
        return null;
    }

    fn parseTildeSequence(self: *Self, params: []const u8, mods: Modifiers) ?Key {
        _ = self;

        // Extract the number before any semicolon
        var num_end: usize = params.len;
        if (std.mem.indexOf(u8, params, ";")) |pos| {
            num_end = pos;
        }

        const num = std.fmt.parseInt(u8, params[0..num_end], 10) catch return null;

        return switch (num) {
            1 => Key.special(.home, mods),
            2 => Key.special(.insert, mods),
            3 => Key.special(.delete, mods),
            4 => Key.special(.end, mods),
            5 => Key.special(.page_up, mods),
            6 => Key.special(.page_down, mods),
            7 => Key.special(.home, mods),
            8 => Key.special(.end, mods),
            11 => Key.special(.f1, mods),
            12 => Key.special(.f2, mods),
            13 => Key.special(.f3, mods),
            14 => Key.special(.f4, mods),
            15 => Key.special(.f5, mods),
            17 => Key.special(.f6, mods),
            18 => Key.special(.f7, mods),
            19 => Key.special(.f8, mods),
            20 => Key.special(.f9, mods),
            21 => Key.special(.f10, mods),
            23 => Key.special(.f11, mods),
            24 => Key.special(.f12, mods),
            else => null,
        };
    }

    /// Reset parser state (e.g., on timeout)
    pub fn reset(self: *Self) void {
        self.state = .ground;
        self.buf_len = 0;
    }

    /// Check if we're in the middle of a sequence
    pub fn isPending(self: *const Self) bool {
        return self.state != .ground;
    }

    /// Parse SGR mouse event from buf contents. Final byte is 'M' (press/motion) or 'm' (release).
    fn parseSGRMouse(self: *Self, final: u8) ?InputEvent {
        const params = self.buf[0..self.buf_len];

        // Parse "button;x;y"
        var parts: [3][]const u8 = undefined;
        var part_count: usize = 0;
        var start: usize = 0;
        for (params, 0..) |c, i| {
            if (c == ';') {
                if (part_count < 3) {
                    parts[part_count] = params[start..i];
                    part_count += 1;
                }
                start = i + 1;
            }
        }
        if (part_count < 3) {
            parts[part_count] = params[start..];
            part_count += 1;
        }

        if (part_count != 3) return null;

        const button_code = std.fmt.parseInt(u16, parts[0], 10) catch return null;
        const raw_x = std.fmt.parseInt(u16, parts[1], 10) catch return null;
        const raw_y = std.fmt.parseInt(u16, parts[2], 10) catch return null;

        // x,y are 1-indexed from terminal
        const x = raw_x -| 1;
        const y = raw_y -| 1;

        // Decode modifier bits from button_code
        var mods = Modifiers{};
        mods.shift = (button_code & 4) != 0;
        mods.alt = (button_code & 8) != 0;
        mods.ctrl = (button_code & 16) != 0;

        // Low 2 bits determine button, bit 6-7 determine scroll
        const btn_low = button_code & 3;
        const is_motion = (button_code & 32) != 0;
        const is_scroll = (button_code & 64) != 0;

        if (is_scroll) {
            return .{ .mouse = .{
                .kind = if (btn_low == 0) .scroll_up else .scroll_down,
                .button = .none,
                .x = x,
                .y = y,
                .mods = mods,
            } };
        }

        const button: MouseButton = switch (btn_low) {
            0 => .left,
            1 => .middle,
            2 => .right,
            else => .none,
        };

        const kind: MouseEventKind = if (final == 'm')
            .release
        else if (is_motion)
            .drag
        else
            .press;

        return .{ .mouse = .{
            .kind = kind,
            .button = button,
            .x = x,
            .y = y,
            .mods = mods,
        } };
    }

    /// Decode a UTF-8 byte sequence into a codepoint
    fn decodeUtf8(bytes: []const u8) u21 {
        return switch (bytes.len) {
            2 => (@as(u21, bytes[0] & 0x1F) << 6) | @as(u21, bytes[1] & 0x3F),
            3 => (@as(u21, bytes[0] & 0x0F) << 12) |
                (@as(u21, bytes[1] & 0x3F) << 6) |
                @as(u21, bytes[2] & 0x3F),
            4 => (@as(u21, bytes[0] & 0x07) << 18) |
                (@as(u21, bytes[1] & 0x3F) << 12) |
                (@as(u21, bytes[2] & 0x3F) << 6) |
                @as(u21, bytes[3] & 0x3F),
            else => 0xFFFD, // replacement character
        };
    }
};

test "input parser basic" {
    var parser = InputParser{};

    // Regular character
    const event_a = parser.feed('a');
    try std.testing.expect(event_a != null);
    try std.testing.expectEqual(KeyCode{ .char = 'a' }, event_a.?.key.code);

    // Ctrl+Q
    const event_ctrl_q = parser.feed(17); // ASCII 17 = Ctrl+Q
    try std.testing.expect(event_ctrl_q != null);
    try std.testing.expect(event_ctrl_q.?.key.mods.ctrl);
}

test "input parser arrow keys" {
    var parser = InputParser{};

    // Up arrow: ESC [ A
    try std.testing.expect(parser.feed(0x1b) == null);
    try std.testing.expect(parser.feed('[') == null);
    const event = parser.feed('A');
    try std.testing.expect(event != null);
    try std.testing.expectEqual(KeyCode.up, event.?.key.code);
}

test "input parser SGR mouse press" {
    var parser = InputParser{};

    // Left click at (10, 20): \x1b[<0;11;21M
    const seq = "\x1b[<0;11;21M";
    var result: ?InputEvent = null;
    for (seq) |byte| {
        result = parser.feed(byte);
    }
    try std.testing.expect(result != null);
    const mouse = result.?.mouse;
    try std.testing.expectEqual(MouseEventKind.press, mouse.kind);
    try std.testing.expectEqual(MouseButton.left, mouse.button);
    try std.testing.expectEqual(@as(u16, 10), mouse.x);
    try std.testing.expectEqual(@as(u16, 20), mouse.y);
}

test "input parser SGR mouse release" {
    var parser = InputParser{};

    // Left release at (5, 3): \x1b[<0;6;4m
    const seq = "\x1b[<0;6;4m";
    var result: ?InputEvent = null;
    for (seq) |byte| {
        result = parser.feed(byte);
    }
    try std.testing.expect(result != null);
    const mouse = result.?.mouse;
    try std.testing.expectEqual(MouseEventKind.release, mouse.kind);
    try std.testing.expectEqual(MouseButton.left, mouse.button);
    try std.testing.expectEqual(@as(u16, 5), mouse.x);
    try std.testing.expectEqual(@as(u16, 3), mouse.y);
}

test "input parser SGR scroll" {
    var parser = InputParser{};

    // Scroll up: \x1b[<64;10;5M
    const seq = "\x1b[<64;10;5M";
    var result: ?InputEvent = null;
    for (seq) |byte| {
        result = parser.feed(byte);
    }
    try std.testing.expect(result != null);
    const mouse = result.?.mouse;
    try std.testing.expectEqual(MouseEventKind.scroll_up, mouse.kind);
}

test "input parser SGR mouse with modifiers" {
    var parser = InputParser{};

    // Ctrl+left click: button_code = 0 + 16 = 16
    const seq = "\x1b[<16;1;1M";
    var result: ?InputEvent = null;
    for (seq) |byte| {
        result = parser.feed(byte);
    }
    try std.testing.expect(result != null);
    const mouse = result.?.mouse;
    try std.testing.expectEqual(MouseEventKind.press, mouse.kind);
    try std.testing.expectEqual(MouseButton.left, mouse.button);
    try std.testing.expect(mouse.mods.ctrl);
}
