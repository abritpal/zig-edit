const std = @import("std");
const Terminal = @import("terminal/term.zig").Terminal;
const Editor = @import("editor.zig").Editor;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Initialize terminal
    var term = try Terminal.init();
    defer term.deinit();

    try term.enableRawMode();

    // Initialize editor
    var editor = try Editor.init(allocator, &term);
    defer editor.deinit();

    // Parse command line arguments
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    // Open file if provided
    if (args.len > 1) {
        editor.openFile(args[1]) catch |err| {
            std.debug.print("Error opening file: {}\n", .{err});
            return err;
        };
    }

    // Main event loop
    while (editor.running) {
        try editor.render();
        try editor.handleInput();
    }
}

// Re-export tests from submodules
test {
    _ = @import("buffer/gap_buffer.zig");
    _ = @import("buffer/history.zig");
    _ = @import("terminal/input.zig");
    _ = @import("render/framebuffer.zig");
    _ = @import("render/color.zig");
    _ = @import("platform/clipboard.zig");
    _ = @import("unicode/width.zig");
}
