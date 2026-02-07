const std = @import("std");
const posix = std.posix;

/// Terminal control for raw mode input and output (POSIX implementation)
pub const Terminal = struct {
    original_termios: posix.termios,
    tty_fd: posix.fd_t,
    owns_fd: bool,

    const Self = @This();

    /// Initialize terminal - saves current settings
    pub fn init() !Self {
        // Try /dev/tty first (works in most interactive terminals)
        // Fall back to stdin if not available (for some terminal emulators)
        const tty_fd = posix.open("/dev/tty", .{ .ACCMODE = .RDWR }, 0) catch |err| {
            if (err == error.Unexpected or err == error.DeviceBusy) {
                // Fall back to stdin - check if it's a TTY
                const stdin_fd = std.io.getStdIn().handle;
                if (!posix.isatty(stdin_fd)) {
                    return error.NotATty;
                }
                const original_termios = try posix.tcgetattr(stdin_fd);
                return Self{
                    .original_termios = original_termios,
                    .tty_fd = stdin_fd,
                    .owns_fd = false,
                };
            }
            return err;
        };

        const original_termios = try posix.tcgetattr(tty_fd);

        return Self{
            .original_termios = original_termios,
            .tty_fd = tty_fd,
            .owns_fd = true,
        };
    }

    /// Restore terminal settings and close
    pub fn deinit(self: *Self) void {
        // Restore original terminal settings
        posix.tcsetattr(self.tty_fd, .FLUSH, self.original_termios) catch {};

        // Disable mouse tracking, leave alternate screen buffer, show cursor
        const cleanup = "\x1b[?1006l\x1b[?1002l\x1b[?1000l\x1b[?1049l\x1b[?25h";
        _ = posix.write(self.tty_fd, cleanup) catch {};

        // Only close if we opened /dev/tty ourselves
        if (self.owns_fd) {
            posix.close(self.tty_fd);
        }
    }

    /// Enable raw mode for character-by-character input
    pub fn enableRawMode(self: *Self) !void {
        var raw = self.original_termios;

        // Input flags: disable break signal, CR to NL, parity check, strip 8th bit, XON/XOFF
        raw.iflag.BRKINT = false;
        raw.iflag.ICRNL = false;
        raw.iflag.INPCK = false;
        raw.iflag.ISTRIP = false;
        raw.iflag.IXON = false;

        // Output flags: disable post-processing
        raw.oflag.OPOST = false;

        // Control flags: set 8 bits per byte
        raw.cflag.CSIZE = .CS8;

        // Local flags: disable echo, canonical mode, signals, extended input
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.lflag.IEXTEN = false;

        // Control characters: minimum 0 bytes, no timeout (blocking read)
        raw.cc[@intFromEnum(posix.V.MIN)] = 0;
        raw.cc[@intFromEnum(posix.V.TIME)] = 1; // 100ms timeout

        try posix.tcsetattr(self.tty_fd, .FLUSH, raw);

        // Hide cursor, enable alternate screen buffer, and enable mouse tracking
        try self.writeAll("\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1002h\x1b[?1006h");
    }

    /// Get terminal size in columns and rows
    pub fn getSize(self: *Self) !struct { cols: u16, rows: u16 } {
        var wsz: posix.winsize = undefined;
        const result = posix.system.ioctl(self.tty_fd, posix.T.IOCGWINSZ, @intFromPtr(&wsz));
        if (result != 0) {
            return error.IoctlFailed;
        }
        return .{ .cols = wsz.col, .rows = wsz.row };
    }

    /// Read input bytes (non-blocking with timeout)
    pub fn read(self: *Self, buf: []u8) !usize {
        return posix.read(self.tty_fd, buf) catch |err| {
            if (err == error.WouldBlock) return 0;
            return err;
        };
    }

    /// Write output bytes
    pub fn writeAll(self: *Self, data: []const u8) !void {
        var written: usize = 0;
        while (written < data.len) {
            written += try posix.write(self.tty_fd, data[written..]);
        }
    }

    /// Move cursor to position (0-indexed)
    pub fn setCursor(self: *Self, x: u16, y: u16) !void {
        var buf: [32]u8 = undefined;
        const seq = std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ y + 1, x + 1 }) catch return;
        try self.writeAll(seq);
    }

    /// Clear the screen
    pub fn clear(self: *Self) !void {
        try self.writeAll("\x1b[2J\x1b[H");
    }

    /// Show or hide cursor
    pub fn showCursor(self: *Self, show: bool) !void {
        if (show) {
            try self.writeAll("\x1b[?25h");
        } else {
            try self.writeAll("\x1b[?25l");
        }
    }
};

test "terminal init and deinit" {
    // This test requires a TTY, skip in CI
    var term = Terminal.init() catch return;
    defer term.deinit();
}
