const std = @import("std");
const windows = std.os.windows;

/// Terminal control using Windows Console API with VT processing
pub const Terminal = struct {
    stdin_handle: windows.HANDLE,
    stdout_handle: windows.HANDLE,
    original_input_mode: windows.DWORD,
    original_output_mode: windows.DWORD,

    const Self = @This();

    // Console mode flags
    const ENABLE_VIRTUAL_TERMINAL_PROCESSING: windows.DWORD = 0x0004;
    const ENABLE_VIRTUAL_TERMINAL_INPUT: windows.DWORD = 0x0200;
    const ENABLE_PROCESSED_OUTPUT: windows.DWORD = 0x0001;
    const ENABLE_WINDOW_INPUT: windows.DWORD = 0x0008;
    const ENABLE_MOUSE_INPUT: windows.DWORD = 0x0010;
    const ENABLE_PROCESSED_INPUT: windows.DWORD = 0x0001;
    const ENABLE_LINE_INPUT: windows.DWORD = 0x0002;
    const ENABLE_ECHO_INPUT: windows.DWORD = 0x0004;

    /// Initialize terminal - saves current console mode settings
    pub fn init() !Self {
        const stdin_handle = windows.GetStdHandle(windows.STD_INPUT_HANDLE) catch
            return error.NotATty;
        const stdout_handle = windows.GetStdHandle(windows.STD_OUTPUT_HANDLE) catch
            return error.NotATty;

        var original_input_mode: windows.DWORD = 0;
        var original_output_mode: windows.DWORD = 0;

        if (windows.kernel32.GetConsoleMode(stdin_handle, &original_input_mode) == 0)
            return error.NotATty;
        if (windows.kernel32.GetConsoleMode(stdout_handle, &original_output_mode) == 0)
            return error.NotATty;

        return Self{
            .stdin_handle = stdin_handle,
            .stdout_handle = stdout_handle,
            .original_input_mode = original_input_mode,
            .original_output_mode = original_output_mode,
        };
    }

    /// Restore console mode settings
    pub fn deinit(self: *Self) void {
        // Disable mouse tracking, leave alternate screen, show cursor
        const cleanup = "\x1b[?1006l\x1b[?1002l\x1b[?1000l\x1b[?1049l\x1b[?25h";
        self.writeAll(cleanup) catch {};

        // Restore original console modes
        _ = windows.kernel32.SetConsoleMode(self.stdin_handle, self.original_input_mode);
        _ = windows.kernel32.SetConsoleMode(self.stdout_handle, self.original_output_mode);
    }

    /// Enable raw mode — VT input + VT output processing
    pub fn enableRawMode(self: *Self) !void {
        // Input: enable VT input, disable line input/echo/processed input
        const input_mode: windows.DWORD = ENABLE_VIRTUAL_TERMINAL_INPUT | ENABLE_WINDOW_INPUT | ENABLE_MOUSE_INPUT;
        if (windows.kernel32.SetConsoleMode(self.stdin_handle, input_mode) == 0)
            return error.Unexpected;

        // Output: enable VT processing
        const output_mode: windows.DWORD = self.original_output_mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING | ENABLE_PROCESSED_OUTPUT;
        if (windows.kernel32.SetConsoleMode(self.stdout_handle, output_mode) == 0)
            return error.Unexpected;

        // Hide cursor, enable alternate screen buffer, enable mouse tracking
        try self.writeAll("\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1002h\x1b[?1006h");
    }

    /// Get terminal size in columns and rows
    pub fn getSize(self: *Self) !struct { cols: u16, rows: u16 } {
        var info: windows.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (windows.kernel32.GetConsoleScreenBufferInfo(self.stdout_handle, &info) == 0)
            return error.IoctlFailed;
        const cols: u16 = @intCast(info.srWindow.Right - info.srWindow.Left + 1);
        const rows: u16 = @intCast(info.srWindow.Bottom - info.srWindow.Top + 1);
        return .{ .cols = cols, .rows = rows };
    }

    /// Read input bytes
    pub fn read(self: *Self, buf: []u8) !usize {
        var bytes_read: windows.DWORD = 0;
        const result = windows.kernel32.ReadFile(
            self.stdin_handle,
            buf.ptr,
            @intCast(buf.len),
            &bytes_read,
            null,
        );
        if (result == 0) {
            return 0;
        }
        return @intCast(bytes_read);
    }

    /// Write output bytes
    pub fn writeAll(self: *Self, data: []const u8) !void {
        var written: usize = 0;
        while (written < data.len) {
            var bytes_written: windows.DWORD = 0;
            const remaining = data[written..];
            const to_write: windows.DWORD = @intCast(@min(remaining.len, std.math.maxInt(windows.DWORD)));
            const result = windows.kernel32.WriteFile(
                self.stdout_handle,
                remaining.ptr,
                to_write,
                &bytes_written,
                null,
            );
            if (result == 0) return error.Unexpected;
            written += @intCast(bytes_written);
        }
    }

    /// Move cursor to position (0-indexed)
    pub fn setCursor(self: *Self, x: u16, y: u16) !void {
        var buf_arr: [32]u8 = undefined;
        const seq = std.fmt.bufPrint(&buf_arr, "\x1b[{d};{d}H", .{ y + 1, x + 1 }) catch return;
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
