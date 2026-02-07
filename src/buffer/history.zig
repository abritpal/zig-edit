const std = @import("std");
const Allocator = std.mem.Allocator;
const GapBuffer = @import("gap_buffer.zig").GapBuffer;

/// Represents a single edit operation that can be undone/redone
pub const Edit = struct {
    kind: Kind,
    pos: usize,
    text: []const u8, // Owned by History - will be freed when edit is removed

    pub const Kind = enum {
        insert, // Text was inserted at pos
        delete, // Text was deleted from pos
    };
};

/// Manages undo/redo history for text editing
pub const History = struct {
    allocator: Allocator,
    undo_stack: std.ArrayList(Edit),
    redo_stack: std.ArrayList(Edit),

    const Self = @This();

    pub fn init(allocator: Allocator) Self {
        return Self{
            .allocator = allocator,
            .undo_stack = std.ArrayList(Edit).init(allocator),
            .redo_stack = std.ArrayList(Edit).init(allocator),
        };
    }

    pub fn deinit(self: *Self) void {
        self.clearStack(&self.undo_stack);
        self.clearStack(&self.redo_stack);
        self.undo_stack.deinit();
        self.redo_stack.deinit();
    }

    fn clearStack(self: *Self, stack: *std.ArrayList(Edit)) void {
        for (stack.items) |edit| {
            self.allocator.free(edit.text);
        }
        stack.clearRetainingCapacity();
    }

    /// Record an edit operation. Clears the redo stack.
    /// The text is copied and owned by History.
    pub fn record(self: *Self, kind: Edit.Kind, pos: usize, text: []const u8) !void {
        // Clear redo stack on new edit
        self.clearStack(&self.redo_stack);

        // Copy the text
        const text_copy = try self.allocator.dupe(u8, text);

        try self.undo_stack.append(.{
            .kind = kind,
            .pos = pos,
            .text = text_copy,
        });
    }

    /// Record insertion of a single character
    pub fn recordInsert(self: *Self, pos: usize, char: u8) !void {
        // Clear redo stack
        self.clearStack(&self.redo_stack);

        const text = try self.allocator.alloc(u8, 1);
        text[0] = char;

        try self.undo_stack.append(.{
            .kind = .insert,
            .pos = pos,
            .text = text,
        });
    }

    /// Record deletion of a single character (call BEFORE deleting)
    pub fn recordDelete(self: *Self, pos: usize, char: u8) !void {
        // Clear redo stack
        self.clearStack(&self.redo_stack);

        const text = try self.allocator.alloc(u8, 1);
        text[0] = char;

        try self.undo_stack.append(.{
            .kind = .delete,
            .pos = pos,
            .text = text,
        });
    }

    /// Undo the last edit. Returns the new cursor position, or null if nothing to undo.
    pub fn undo(self: *Self, buffer: *GapBuffer(u8)) ?usize {
        const edit = self.undo_stack.pop() orelse return null;

        // Apply the inverse operation
        const new_pos = switch (edit.kind) {
            .insert => blk: {
                // Was an insert, so delete to undo
                buffer.delete(edit.pos, edit.pos + edit.text.len);
                break :blk edit.pos;
            },
            .delete => blk: {
                // Was a delete, so insert to undo
                buffer.insert(edit.pos, edit.text) catch return null;
                break :blk edit.pos + edit.text.len;
            },
        };

        // Move to redo stack (don't free the text - transfer ownership)
        self.redo_stack.append(edit) catch {
            // If we can't append to redo, free the text
            self.allocator.free(edit.text);
            return new_pos;
        };

        return new_pos;
    }

    /// Redo the last undone edit. Returns the new cursor position, or null if nothing to redo.
    pub fn redo(self: *Self, buffer: *GapBuffer(u8)) ?usize {
        const edit = self.redo_stack.pop() orelse return null;

        // Apply the original operation
        const new_pos = switch (edit.kind) {
            .insert => blk: {
                // Re-insert
                buffer.insert(edit.pos, edit.text) catch return null;
                break :blk edit.pos + edit.text.len;
            },
            .delete => blk: {
                // Re-delete
                buffer.delete(edit.pos, edit.pos + edit.text.len);
                break :blk edit.pos;
            },
        };

        // Move back to undo stack
        self.undo_stack.append(edit) catch {
            self.allocator.free(edit.text);
            return new_pos;
        };

        return new_pos;
    }

    /// Clear all history (e.g., when loading a new file)
    pub fn clear(self: *Self) void {
        self.clearStack(&self.undo_stack);
        self.clearStack(&self.redo_stack);
    }

    /// Check if there are edits to undo
    pub fn canUndo(self: *const Self) bool {
        return self.undo_stack.items.len > 0;
    }

    /// Check if there are edits to redo
    pub fn canRedo(self: *const Self) bool {
        return self.redo_stack.items.len > 0;
    }
};

// Tests
test "history insert then undo" {
    const allocator = std.testing.allocator;

    var buffer = GapBuffer(u8).init(allocator);
    defer buffer.deinit();

    var history = History.init(allocator);
    defer history.deinit();

    // Insert "hello"
    try buffer.insert(0, "hello");
    try history.record(.insert, 0, "hello");

    try std.testing.expectEqual(@as(usize, 5), buffer.len());

    // Undo
    const pos = history.undo(&buffer);
    try std.testing.expect(pos != null);
    try std.testing.expectEqual(@as(usize, 0), pos.?);
    try std.testing.expectEqual(@as(usize, 0), buffer.len());
}

test "history delete then undo" {
    const allocator = std.testing.allocator;

    var buffer = try GapBuffer(u8).initWithContent(allocator, "hello");
    defer buffer.deinit();

    var history = History.init(allocator);
    defer history.deinit();

    // Record delete of "hel" then delete it
    try history.record(.delete, 0, "hel");
    buffer.delete(0, 3);

    try std.testing.expectEqual(@as(usize, 2), buffer.len());

    // Undo - should restore "hel"
    const pos = history.undo(&buffer);
    try std.testing.expect(pos != null);
    try std.testing.expectEqual(@as(usize, 3), pos.?);
    try std.testing.expectEqual(@as(usize, 5), buffer.len());

    const content = try buffer.toOwnedSlice();
    defer allocator.free(content);
    try std.testing.expectEqualStrings("hello", content);
}

test "history undo then redo" {
    const allocator = std.testing.allocator;

    var buffer = GapBuffer(u8).init(allocator);
    defer buffer.deinit();

    var history = History.init(allocator);
    defer history.deinit();

    // Insert "test"
    try buffer.insert(0, "test");
    try history.record(.insert, 0, "test");

    // Undo
    _ = history.undo(&buffer);
    try std.testing.expectEqual(@as(usize, 0), buffer.len());

    // Redo
    const pos = history.redo(&buffer);
    try std.testing.expect(pos != null);
    try std.testing.expectEqual(@as(usize, 4), pos.?);
    try std.testing.expectEqual(@as(usize, 4), buffer.len());
}

test "history new edit clears redo" {
    const allocator = std.testing.allocator;

    var buffer = GapBuffer(u8).init(allocator);
    defer buffer.deinit();

    var history = History.init(allocator);
    defer history.deinit();

    // Insert, undo, then new edit
    try buffer.insert(0, "first");
    try history.record(.insert, 0, "first");

    _ = history.undo(&buffer);
    try std.testing.expect(history.canRedo());

    // New edit should clear redo stack
    try buffer.insert(0, "second");
    try history.record(.insert, 0, "second");

    try std.testing.expect(!history.canRedo());
}
