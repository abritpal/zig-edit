const builtin = @import("builtin");

pub const Terminal = switch (builtin.os.tag) {
    .windows => @import("term_windows.zig").Terminal,
    else => @import("term_posix.zig").Terminal,
};

test {
    _ = @import("term_posix.zig");
}
