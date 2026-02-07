const std = @import("std");
const Allocator = std.mem.Allocator;
const Terminal = @import("../terminal/term.zig").Terminal;
const color_mod = @import("color.zig");
pub const Rgb = color_mod.Rgb;
pub const Theme = color_mod.Theme;

/// Color representation supporting indexed and true color
pub const Color = union(enum) {
    default,
    indexed: u8, // 0-15 standard, 16-255 extended palette
    rgb: struct { r: u8, g: u8, b: u8 },

    pub const black = Color{ .indexed = 0 };
    pub const red = Color{ .indexed = 1 };
    pub const green = Color{ .indexed = 2 };
    pub const yellow = Color{ .indexed = 3 };
    pub const blue = Color{ .indexed = 4 };
    pub const magenta = Color{ .indexed = 5 };
    pub const cyan = Color{ .indexed = 6 };
    pub const white = Color{ .indexed = 7 };
    pub const bright_black = Color{ .indexed = 8 };
    pub const bright_white = Color{ .indexed = 15 };

    /// Create Color from Rgb struct
    pub fn fromRgb(rgb: Rgb) Color {
        return Color{ .rgb = .{ .r = rgb.r, .g = rgb.g, .b = rgb.b } };
    }

    pub fn eql(self: Color, other: Color) bool {
        return switch (self) {
            .default => other == .default,
            .indexed => |i| switch (other) {
                .indexed => |j| i == j,
                else => false,
            },
            .rgb => |c1| switch (other) {
                .rgb => |c2| c1.r == c2.r and c1.g == c2.g and c1.b == c2.b,
                else => false,
            },
        };
    }
};

/// Text attributes
pub const Attrs = packed struct(u8) {
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    reverse: bool = false,
    _padding: u3 = 0,

    pub fn eql(self: Attrs, other: Attrs) bool {
        return @as(u8, @bitCast(self)) == @as(u8, @bitCast(other));
    }
};

/// A single cell in the framebuffer
pub const Cell = struct {
    char: u21 = ' ',
    fg: Color = .default,
    bg: Color = .default,
    attrs: Attrs = .{},

    pub fn eql(self: Cell, other: Cell) bool {
        return self.char == other.char and
            self.fg.eql(other.fg) and
            self.bg.eql(other.bg) and
            self.attrs.eql(other.attrs);
    }
};

/// Framebuffer for rendering terminal UI
pub const Framebuffer = struct {
    allocator: Allocator,
    cells: []Cell,
    prev_cells: []Cell, // For diff-based rendering
    width: u16,
    height: u16,
    cursor_x: u16,
    cursor_y: u16,
    cursor_visible: bool,

    const Self = @This();

    pub fn init(allocator: Allocator, width: u16, height: u16) !Self {
        const size = @as(usize, width) * @as(usize, height);
        const cells = try allocator.alloc(Cell, size);
        const prev_cells = try allocator.alloc(Cell, size);

        // Initialize with spaces
        @memset(cells, Cell{});
        // Mark prev_cells as different to force initial full render
        for (prev_cells) |*cell| {
            cell.* = Cell{ .char = 0 };
        }

        return Self{
            .allocator = allocator,
            .cells = cells,
            .prev_cells = prev_cells,
            .width = width,
            .height = height,
            .cursor_x = 0,
            .cursor_y = 0,
            .cursor_visible = true,
        };
    }

    pub fn deinit(self: *Self) void {
        self.allocator.free(self.cells);
        self.allocator.free(self.prev_cells);
        self.* = undefined;
    }

    /// Resize the framebuffer
    pub fn resize(self: *Self, width: u16, height: u16) !void {
        if (width == self.width and height == self.height) return;

        const new_size = @as(usize, width) * @as(usize, height);
        const new_cells = try self.allocator.alloc(Cell, new_size);
        const new_prev = try self.allocator.alloc(Cell, new_size);

        @memset(new_cells, Cell{});
        for (new_prev) |*cell| {
            cell.* = Cell{ .char = 0 };
        }

        self.allocator.free(self.cells);
        self.allocator.free(self.prev_cells);

        self.cells = new_cells;
        self.prev_cells = new_prev;
        self.width = width;
        self.height = height;
    }

    /// Clear all cells to default
    pub fn clear(self: *Self) void {
        @memset(self.cells, Cell{});
    }

    /// Get cell at position (bounds checked)
    pub fn getCell(self: *const Self, x: u16, y: u16) ?*const Cell {
        if (x >= self.width or y >= self.height) return null;
        return &self.cells[@as(usize, y) * self.width + x];
    }

    /// Set cell at position
    pub fn setCell(self: *Self, x: u16, y: u16, cell: Cell) void {
        if (x >= self.width or y >= self.height) return;
        self.cells[@as(usize, y) * self.width + x] = cell;
    }

    /// Put a character at position with default colors
    pub fn putChar(self: *Self, x: u16, y: u16, char: u21) void {
        self.setCell(x, y, .{ .char = char });
    }

    /// Put a string at position (ASCII/UTF-8)
    pub fn putString(self: *Self, x: u16, y: u16, str: []const u8, fg: Color, bg: Color) void {
        var col = x;
        for (str) |c| {
            if (col >= self.width) break;
            self.setCell(col, y, .{ .char = c, .fg = fg, .bg = bg });
            col += 1;
        }
    }

    /// Put a string with default colors
    pub fn putText(self: *Self, x: u16, y: u16, str: []const u8) void {
        self.putString(x, y, str, .default, .default);
    }

    /// Fill a rectangle with a character
    pub fn fillRect(self: *Self, x: u16, y: u16, w: u16, h: u16, cell: Cell) void {
        var row: u16 = y;
        while (row < y + h and row < self.height) : (row += 1) {
            var col: u16 = x;
            while (col < x + w and col < self.width) : (col += 1) {
                self.setCell(col, row, cell);
            }
        }
    }

    /// Draw a horizontal line
    pub fn hline(self: *Self, x: u16, y: u16, length: u16, char: u21, fg: Color, bg: Color) void {
        var col = x;
        while (col < x + length and col < self.width) : (col += 1) {
            self.setCell(col, y, .{ .char = char, .fg = fg, .bg = bg });
        }
    }

    /// Render the framebuffer to terminal using diff-based updates
    pub fn render(self: *Self, term: *Terminal) !void {
        var output = std.ArrayList(u8).init(self.allocator);
        defer output.deinit();

        var writer = output.writer();

        // Track current state to minimize escape sequences
        var current_fg: Color = .default;
        var current_bg: Color = .default;
        var current_attrs: Attrs = .{};
        var last_x: ?u16 = null;
        var last_y: ?u16 = null;

        var y: u16 = 0;
        while (y < self.height) : (y += 1) {
            var x: u16 = 0;
            while (x < self.width) : (x += 1) {
                const idx = @as(usize, y) * self.width + x;
                const cell = self.cells[idx];
                const prev = self.prev_cells[idx];

                // Skip if cell hasn't changed
                if (cell.eql(prev)) {
                    last_x = null; // Need to reposition cursor
                    continue;
                }

                // Position cursor if needed
                if (last_x == null or last_y != y or last_x.? + 1 != x) {
                    try writer.print("\x1b[{d};{d}H", .{ y + 1, x + 1 });
                }

                // Update colors if changed
                if (!cell.fg.eql(current_fg) or !cell.bg.eql(current_bg) or !cell.attrs.eql(current_attrs)) {
                    try self.writeStyle(writer, cell.fg, cell.bg, cell.attrs);
                    current_fg = cell.fg;
                    current_bg = cell.bg;
                    current_attrs = cell.attrs;
                }

                // Write character
                if (cell.char < 128) {
                    try writer.writeByte(@intCast(cell.char));
                } else {
                    var buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cell.char, &buf) catch 1;
                    try writer.writeAll(buf[0..len]);
                }

                last_x = x;
                last_y = y;

                // Update prev buffer
                self.prev_cells[idx] = cell;
            }
        }

        // Reset attributes and position cursor
        try writer.writeAll("\x1b[0m");
        if (self.cursor_visible) {
            try writer.print("\x1b[{d};{d}H", .{ self.cursor_y + 1, self.cursor_x + 1 });
            try writer.writeAll("\x1b[?25h");
        } else {
            try writer.writeAll("\x1b[?25l");
        }

        try term.writeAll(output.items);
    }

    fn writeStyle(self: *Self, writer: anytype, fg: Color, bg: Color, attrs: Attrs) !void {
        _ = self;

        try writer.writeAll("\x1b[0"); // Reset first

        if (attrs.bold) try writer.writeAll(";1");
        if (attrs.dim) try writer.writeAll(";2");
        if (attrs.italic) try writer.writeAll(";3");
        if (attrs.underline) try writer.writeAll(";4");
        if (attrs.reverse) try writer.writeAll(";7");

        switch (fg) {
            .default => {},
            .indexed => |i| {
                if (i < 8) {
                    try writer.print(";{d}", .{30 + i});
                } else if (i < 16) {
                    try writer.print(";{d}", .{90 + i - 8});
                } else {
                    try writer.print(";38;5;{d}", .{i});
                }
            },
            .rgb => |c| {
                try writer.print(";38;2;{d};{d};{d}", .{ c.r, c.g, c.b });
            },
        }

        switch (bg) {
            .default => {},
            .indexed => |i| {
                if (i < 8) {
                    try writer.print(";{d}", .{40 + i});
                } else if (i < 16) {
                    try writer.print(";{d}", .{100 + i - 8});
                } else {
                    try writer.print(";48;5;{d}", .{i});
                }
            },
            .rgb => |c| {
                try writer.print(";48;2;{d};{d};{d}", .{ c.r, c.g, c.b });
            },
        }

        try writer.writeAll("m");
    }

    /// Force full redraw on next render
    pub fn invalidate(self: *Self) void {
        for (self.prev_cells) |*cell| {
            cell.* = Cell{ .char = 0 };
        }
    }
};

test "framebuffer basic" {
    const allocator = std.testing.allocator;

    var fb = try Framebuffer.init(allocator, 80, 24);
    defer fb.deinit();

    fb.putText(0, 0, "Hello");
    const cell = fb.getCell(0, 0).?;
    try std.testing.expectEqual(@as(u21, 'H'), cell.char);
}
