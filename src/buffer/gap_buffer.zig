const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode_width = @import("../unicode/width.zig");

/// A gap buffer for efficient text editing operations.
/// The gap buffer maintains a "gap" (unused space) at the cursor position,
/// making insertions and deletions at the cursor O(1) amortized.
pub fn GapBuffer(comptime T: type) type {
    return struct {
        const Self = @This();

        allocator: Allocator,
        /// The underlying storage. Contains: [content before gap] [gap] [content after gap]
        data: []T,
        /// Start of the gap (index of first gap element)
        gap_start: usize,
        /// End of the gap (index after last gap element, i.e., first element after gap)
        gap_end: usize,

        const initial_capacity = 1024;
        const growth_factor = 2;

        /// Initialize an empty gap buffer
        pub fn init(allocator: Allocator) Self {
            return Self{
                .allocator = allocator,
                .data = &[_]T{},
                .gap_start = 0,
                .gap_end = 0,
            };
        }

        /// Initialize from existing content
        pub fn initWithContent(allocator: Allocator, content: []const T) !Self {
            if (content.len == 0) {
                return init(allocator);
            }

            const capacity = @max(content.len * 2, initial_capacity);
            const data = try allocator.alloc(T, capacity);

            // Copy content to the beginning, gap is at the end
            @memcpy(data[0..content.len], content);

            return Self{
                .allocator = allocator,
                .data = data,
                .gap_start = content.len,
                .gap_end = capacity,
            };
        }

        /// Free all allocated memory
        pub fn deinit(self: *Self) void {
            if (self.data.len > 0) {
                self.allocator.free(self.data);
            }
            self.* = undefined;
        }

        /// Get the logical length (excluding the gap)
        pub fn len(self: *const Self) usize {
            return self.data.len - self.gapLen();
        }

        /// Get the gap size
        fn gapLen(self: *const Self) usize {
            return self.gap_end - self.gap_start;
        }

        /// Get element at logical index
        pub fn get(self: *const Self, index: usize) T {
            if (index < self.gap_start) {
                return self.data[index];
            } else {
                return self.data[index + self.gapLen()];
            }
        }

        /// Move the gap to a specific position
        fn moveGap(self: *Self, pos: usize) void {
            if (pos == self.gap_start) return;

            const gap_len = self.gapLen();

            if (pos < self.gap_start) {
                // Move gap left: shift content right
                const src = self.data[pos..self.gap_start];
                const dst = self.data[pos + gap_len .. self.gap_end];
                std.mem.copyBackwards(T, dst, src);
            } else {
                // Move gap right: shift content left
                const move_count = pos - self.gap_start;
                const src = self.data[self.gap_end .. self.gap_end + move_count];
                const dst = self.data[self.gap_start .. self.gap_start + move_count];
                @memcpy(dst, src);
            }

            self.gap_end = pos + gap_len;
            self.gap_start = pos;
        }

        /// Ensure there's enough space for n new elements
        fn ensureCapacity(self: *Self, additional: usize) !void {
            if (self.gapLen() >= additional) return;

            const old_len = self.len();
            const new_capacity = @max(
                self.data.len * growth_factor,
                old_len + additional + initial_capacity,
            );

            const new_data = try self.allocator.alloc(T, new_capacity);

            // Copy content before gap
            if (self.gap_start > 0) {
                @memcpy(new_data[0..self.gap_start], self.data[0..self.gap_start]);
            }

            // Copy content after gap (move to end of new buffer)
            const after_gap_len = self.data.len - self.gap_end;
            if (after_gap_len > 0) {
                const new_after_start = new_capacity - after_gap_len;
                @memcpy(new_data[new_after_start..new_capacity], self.data[self.gap_end..]);
                self.gap_end = new_after_start;
            } else {
                self.gap_end = new_capacity;
            }

            if (self.data.len > 0) {
                self.allocator.free(self.data);
            }
            self.data = new_data;
        }

        /// Insert elements at position
        pub fn insert(self: *Self, pos: usize, items: []const T) !void {
            try self.ensureCapacity(items.len);
            self.moveGap(pos);

            @memcpy(self.data[self.gap_start .. self.gap_start + items.len], items);
            self.gap_start += items.len;
        }

        /// Insert a single element at position
        pub fn insertOne(self: *Self, pos: usize, item: T) !void {
            try self.ensureCapacity(1);
            self.moveGap(pos);

            self.data[self.gap_start] = item;
            self.gap_start += 1;
        }

        /// Delete elements from start to end (exclusive)
        pub fn delete(self: *Self, start: usize, end: usize) void {
            if (start >= end) return;

            self.moveGap(start);
            self.gap_end += (end - start);
        }

        /// Delete a single element at position
        pub fn deleteOne(self: *Self, pos: usize) void {
            self.delete(pos, pos + 1);
        }

        /// Get a slice of the content before the gap
        pub fn sliceBefore(self: *const Self) []const T {
            return self.data[0..self.gap_start];
        }

        /// Get a slice of the content after the gap
        pub fn sliceAfter(self: *const Self) []const T {
            return self.data[self.gap_end..];
        }

        /// Copy all content to a contiguous slice
        pub fn copyToSlice(self: *const Self, dest: []T) void {
            const before = self.sliceBefore();
            const after = self.sliceAfter();

            @memcpy(dest[0..before.len], before);
            @memcpy(dest[before.len .. before.len + after.len], after);
        }

        /// Allocate and return a copy of all content
        pub fn toOwnedSlice(self: *const Self) ![]T {
            const result = try self.allocator.alloc(T, self.len());
            self.copyToSlice(result);
            return result;
        }

        /// Iterator for reading content sequentially
        pub const Iterator = struct {
            buffer: *const Self,
            index: usize,

            pub fn next(it: *Iterator) ?T {
                if (it.index >= it.buffer.len()) return null;
                const value = it.buffer.get(it.index);
                it.index += 1;
                return value;
            }

            pub fn peek(it: *const Iterator) ?T {
                if (it.index >= it.buffer.len()) return null;
                return it.buffer.get(it.index);
            }
        };

        pub fn iterator(self: *const Self) Iterator {
            return .{ .buffer = self, .index = 0 };
        }

        /// Find next newline from position, returns position after newline or len
        pub fn findLineEnd(self: *const Self, start: usize) usize {
            var pos = start;
            while (pos < self.len()) : (pos += 1) {
                if (self.get(pos) == '\n') {
                    return pos;
                }
            }
            return pos;
        }

        /// Find start of line containing position
        pub fn findLineStart(self: *const Self, pos: usize) usize {
            if (pos == 0) return 0;
            var p = pos;
            while (p > 0) {
                p -= 1;
                if (self.get(p) == '\n') {
                    return p + 1;
                }
            }
            return 0;
        }

        /// Count total lines in buffer
        pub fn countLines(self: *const Self) usize {
            var count: usize = 1;
            var i: usize = 0;
            while (i < self.len()) : (i += 1) {
                if (self.get(i) == '\n') count += 1;
            }
            return count;
        }

        /// Get line number (0-indexed) for a position
        pub fn getLineNumber(self: *const Self, pos: usize) usize {
            var count: usize = 0;
            var i: usize = 0;
            while (i < pos and i < self.len()) : (i += 1) {
                if (self.get(i) == '\n') count += 1;
            }
            return count;
        }

        /// Get column number (0-indexed) for a position
        pub fn getColumn(self: *const Self, pos: usize) usize {
            const line_start = self.findLineStart(pos);
            return pos - line_start;
        }

        /// Get the display column (accounting for wide characters and tabs)
        pub fn getDisplayColumn(self: *const Self, pos: usize) usize {
            const line_start = self.findLineStart(pos);
            var display_col: usize = 0;
            var p = line_start;
            while (p < pos and p < self.len()) {
                const byte = self.get(p);
                if (byte == '\t') {
                    display_col += 4 - (display_col % 4);
                    p += 1;
                } else {
                    const byte_len = unicode_width.utf8ByteLen(byte);
                    // Decode the codepoint from the gap buffer
                    var utf8_buf: [4]u8 = undefined;
                    var i: usize = 0;
                    while (i < byte_len and p + i < self.len()) : (i += 1) {
                        utf8_buf[i] = self.get(p + i);
                    }
                    const decoded = unicode_width.utf8Decode(utf8_buf[0..i]);
                    display_col += unicode_width.codePointWidth(decoded.cp);
                    p += byte_len;
                }
            }
            return display_col;
        }

        /// Move forward by one UTF-8 codepoint from position, returns new position
        pub fn nextCodepoint(self: *const Self, pos: usize) usize {
            if (pos >= self.len()) return pos;
            const byte_len = unicode_width.utf8ByteLen(self.get(pos));
            return @min(pos + byte_len, self.len());
        }

        /// Move backward by one UTF-8 codepoint from position, returns new position
        pub fn prevCodepoint(self: *const Self, pos: usize) usize {
            if (pos == 0) return 0;
            var p = pos - 1;
            // Skip continuation bytes (10xxxxxx)
            while (p > 0 and (self.get(p) & 0xC0) == 0x80) {
                p -= 1;
            }
            return p;
        }

        /// Get the codepoint at a byte position, and how many bytes it takes
        pub fn getCodepoint(self: *const Self, pos: usize) unicode_width.Utf8DecodeResult {
            if (pos >= self.len()) return .{ .cp = 0, .len = 0 };
            const byte = self.get(pos);
            const byte_len = unicode_width.utf8ByteLen(byte);
            var utf8_buf: [4]u8 = undefined;
            var i: usize = 0;
            while (i < byte_len and pos + i < self.len()) : (i += 1) {
                utf8_buf[i] = self.get(pos + i);
            }
            return unicode_width.utf8Decode(utf8_buf[0..i]);
        }

        /// Find the next word boundary from position
        pub fn findNextWord(self: *const Self, pos: usize) usize {
            var p = pos;
            // Skip current word (non-whitespace)
            while (p < self.len() and !isWordBoundary(self.get(p))) {
                p += 1;
            }
            // Skip whitespace/punctuation
            while (p < self.len() and isWordBoundary(self.get(p))) {
                p += 1;
            }
            return p;
        }

        /// Find the previous word boundary from position
        pub fn findPrevWord(self: *const Self, pos: usize) usize {
            if (pos == 0) return 0;
            var p = pos - 1;
            // Skip whitespace/punctuation
            while (p > 0 and isWordBoundary(self.get(p))) {
                p -= 1;
            }
            // Skip word chars
            while (p > 0 and !isWordBoundary(self.get(p - 1))) {
                p -= 1;
            }
            return p;
        }

        /// SIMD-accelerated newline count in a contiguous slice
        fn simdCountNewlines(slice: []const u8) usize {
            const Vec = @Vector(16, u8);
            const newline_vec: Vec = @splat('\n');
            var count: usize = 0;
            var i: usize = 0;

            // Process 16 bytes at a time
            while (i + 16 <= slice.len) : (i += 16) {
                const chunk: Vec = slice[i..][0..16].*;
                const matches = chunk == newline_vec;
                count += @popCount(@as(u16, @bitCast(matches)));
            }

            // Handle remainder
            while (i < slice.len) : (i += 1) {
                if (slice[i] == '\n') count += 1;
            }
            return count;
        }

        /// SIMD-accelerated byte search in a contiguous slice
        /// Returns index of first occurrence of `needle` in `slice`, or null
        fn simdFindByte(slice: []const u8, needle: u8) ?usize {
            const Vec = @Vector(16, u8);
            const needle_vec: Vec = @splat(needle);
            var i: usize = 0;

            while (i + 16 <= slice.len) : (i += 16) {
                const chunk: Vec = slice[i..][0..16].*;
                const matches = chunk == needle_vec;
                const mask = @as(u16, @bitCast(matches));
                if (mask != 0) {
                    return i + @ctz(mask);
                }
            }

            // Handle remainder
            while (i < slice.len) : (i += 1) {
                if (slice[i] == needle) return i;
            }
            return null;
        }

        /// Count newlines using SIMD on the two contiguous halves of the gap buffer
        pub fn countLinesFast(self: *const Self) usize {
            const before = self.sliceBefore();
            const after = self.sliceAfter();
            return simdCountNewlines(before) + simdCountNewlines(after) + 1;
        }

        fn isWordBoundary(c: u8) bool {
            return c == ' ' or c == '\t' or c == '\n' or c == '\r' or
                c == '.' or c == ',' or c == ';' or c == ':' or
                c == '(' or c == ')' or c == '[' or c == ']' or
                c == '{' or c == '}' or c == '<' or c == '>' or
                c == '"' or c == '\'' or c == '/' or c == '\\' or
                c == '-' or c == '+' or c == '=' or c == '!' or
                c == '@' or c == '#' or c == '$' or c == '%' or
                c == '^' or c == '&' or c == '*';
        }
    };
}

// Tests
test "gap buffer basic operations" {
    const allocator = std.testing.allocator;

    var buf = GapBuffer(u8).init(allocator);
    defer buf.deinit();

    // Insert "hello"
    try buf.insert(0, "hello");
    try std.testing.expectEqual(@as(usize, 5), buf.len());

    // Check content
    try std.testing.expectEqual(@as(u8, 'h'), buf.get(0));
    try std.testing.expectEqual(@as(u8, 'o'), buf.get(4));

    // Insert " world" at end
    try buf.insert(5, " world");
    try std.testing.expectEqual(@as(usize, 11), buf.len());

    // Verify full content
    const content = try buf.toOwnedSlice();
    defer allocator.free(content);
    try std.testing.expectEqualStrings("hello world", content);
}

test "gap buffer delete" {
    const allocator = std.testing.allocator;

    var buf = try GapBuffer(u8).initWithContent(allocator, "hello world");
    defer buf.deinit();

    // Delete " world"
    buf.delete(5, 11);
    try std.testing.expectEqual(@as(usize, 5), buf.len());

    const content = try buf.toOwnedSlice();
    defer allocator.free(content);
    try std.testing.expectEqualStrings("hello", content);
}

test "gap buffer insert in middle" {
    const allocator = std.testing.allocator;

    var buf = try GapBuffer(u8).initWithContent(allocator, "helo");
    defer buf.deinit();

    // Insert 'l' at position 2
    try buf.insertOne(2, 'l');

    const content = try buf.toOwnedSlice();
    defer allocator.free(content);
    try std.testing.expectEqualStrings("hello", content);
}

test "gap buffer line operations" {
    const allocator = std.testing.allocator;

    var buf = try GapBuffer(u8).initWithContent(allocator, "line1\nline2\nline3");
    defer buf.deinit();

    try std.testing.expectEqual(@as(usize, 3), buf.countLines());
    try std.testing.expectEqual(@as(usize, 0), buf.findLineStart(3));
    try std.testing.expectEqual(@as(usize, 6), buf.findLineStart(8));
    try std.testing.expectEqual(@as(usize, 5), buf.findLineEnd(0));
    try std.testing.expectEqual(@as(usize, 0), buf.getLineNumber(3));
    try std.testing.expectEqual(@as(usize, 1), buf.getLineNumber(8));
}
