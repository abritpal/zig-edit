const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

/// Cross-platform clipboard operations
/// Uses pbcopy/pbpaste on macOS, xclip/xsel on Linux, clip.exe/powershell on Windows
pub const Clipboard = struct {
    allocator: Allocator,

    pub fn init(allocator: Allocator) Clipboard {
        return .{ .allocator = allocator };
    }

    /// Copy text to the system clipboard
    pub fn copy(self: *Clipboard, text: []const u8) !void {
        if (text.len == 0) return;

        const cmd = switch (builtin.os.tag) {
            .macos => &[_][]const u8{"pbcopy"},
            .linux => &[_][]const u8{ "xclip", "-selection", "clipboard" },
            .windows => &[_][]const u8{"clip.exe"},
            else => return error.UnsupportedPlatform,
        };

        var child = std.process.Child.init(cmd, self.allocator);
        child.stdin_behavior = .Pipe;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;

        try child.spawn();

        if (child.stdin) |stdin| {
            stdin.writeAll(text) catch {};
            stdin.close();
            child.stdin = null;
        }

        _ = child.wait() catch {};
    }

    /// Paste text from the system clipboard
    /// Caller owns returned memory
    pub fn paste(self: *Clipboard) ![]u8 {
        const cmd = switch (builtin.os.tag) {
            .macos => &[_][]const u8{"pbpaste"},
            .linux => &[_][]const u8{ "xclip", "-selection", "clipboard", "-o" },
            .windows => &[_][]const u8{ "powershell.exe", "-NoProfile", "-Command", "Get-Clipboard" },
            else => return error.UnsupportedPlatform,
        };

        var child = std.process.Child.init(cmd, self.allocator);
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Ignore;

        try child.spawn();

        const stdout = child.stdout orelse return error.NoStdout;
        const result = try stdout.readToEndAlloc(self.allocator, 10 * 1024 * 1024); // 10MB max

        _ = child.wait() catch {};

        return result;
    }
};

test "clipboard roundtrip" {
    // Skip this test in CI - requires actual clipboard access
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) {
        return;
    }

    const allocator = std.testing.allocator;
    var clipboard = Clipboard.init(allocator);

    const test_text = "zig-edit clipboard test";
    clipboard.copy(test_text) catch return; // May fail if clipboard tools not available

    const pasted = clipboard.paste() catch return;
    defer allocator.free(pasted);

    // Clipboard might have trailing newline on some systems
    const trimmed = std.mem.trimRight(u8, pasted, "\n\r");
    try std.testing.expectEqualStrings(test_text, trimmed);
}
