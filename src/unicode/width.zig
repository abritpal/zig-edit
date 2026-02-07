const std = @import("std");

/// Returns the display width of a Unicode codepoint.
/// 0 for combining/zero-width, 2 for wide (CJK, emoji), 1 for normal.
pub fn codePointWidth(cp: u21) u2 {
    // Zero-width characters
    if (cp == 0) return 0;
    if (isZeroWidth(cp)) return 0;

    // Wide characters (CJK, fullwidth, emoji)
    if (isWide(cp)) return 2;

    return 1;
}

/// Check if a codepoint is zero-width (combining marks, control chars, etc.)
fn isZeroWidth(cp: u21) bool {
    // C0/C1 control characters (except tab/newline which are handled separately)
    if (cp < 0x20 and cp != '\t' and cp != '\n') return true;
    if (cp >= 0x7F and cp < 0xA0) return true;

    // Soft hyphen
    if (cp == 0x00AD) return true;

    // Combining marks: Mn (Mark, Nonspacing) and Me (Mark, Enclosing)
    // Major combining mark ranges
    if (cp >= 0x0300 and cp <= 0x036F) return true; // Combining Diacritical Marks
    if (cp >= 0x0483 and cp <= 0x0489) return true; // Cyrillic combining
    if (cp >= 0x0591 and cp <= 0x05BD) return true; // Hebrew combining
    if (cp == 0x05BF or cp == 0x05C1 or cp == 0x05C2 or cp == 0x05C4 or cp == 0x05C5 or cp == 0x05C7) return true;
    if (cp >= 0x0610 and cp <= 0x061A) return true; // Arabic combining
    if (cp >= 0x064B and cp <= 0x065F) return true;
    if (cp == 0x0670) return true;
    if (cp >= 0x06D6 and cp <= 0x06DC) return true;
    if (cp >= 0x06DF and cp <= 0x06E4) return true;
    if (cp >= 0x06E7 and cp <= 0x06E8) return true;
    if (cp >= 0x06EA and cp <= 0x06ED) return true;
    if (cp >= 0x0711 and cp <= 0x0711) return true;
    if (cp >= 0x0730 and cp <= 0x074A) return true; // Syriac combining
    if (cp >= 0x07A6 and cp <= 0x07B0) return true; // Thaana combining
    if (cp >= 0x07EB and cp <= 0x07F3) return true;
    if (cp >= 0x0816 and cp <= 0x0819) return true;
    if (cp >= 0x081B and cp <= 0x0823) return true;
    if (cp >= 0x0825 and cp <= 0x0827) return true;
    if (cp >= 0x0829 and cp <= 0x082D) return true;
    if (cp >= 0x0859 and cp <= 0x085B) return true;
    if (cp >= 0x0898 and cp <= 0x089F) return true;
    if (cp >= 0x08CA and cp <= 0x08E1) return true;
    if (cp >= 0x08E3 and cp <= 0x0903) return true;
    if (cp >= 0x093A and cp <= 0x093C) return true; // Devanagari combining
    if (cp >= 0x093E and cp <= 0x094F) return true;
    if (cp >= 0x0951 and cp <= 0x0957) return true;
    if (cp >= 0x0962 and cp <= 0x0963) return true;

    // Thai combining marks
    if (cp >= 0x0E31 and cp <= 0x0E31) return true;
    if (cp >= 0x0E34 and cp <= 0x0E3A) return true;
    if (cp >= 0x0E47 and cp <= 0x0E4E) return true;

    // General combining marks ranges
    if (cp >= 0x1AB0 and cp <= 0x1ACE) return true; // Combining Diacritical Marks Extended
    if (cp >= 0x1DC0 and cp <= 0x1DFF) return true; // Combining Diacritical Marks Supplement
    if (cp >= 0x20D0 and cp <= 0x20F0) return true; // Combining Diacritical Marks for Symbols
    if (cp >= 0xFE00 and cp <= 0xFE0F) return true; // Variation Selectors
    if (cp >= 0xFE20 and cp <= 0xFE2F) return true; // Combining Half Marks

    // Zero Width Space, ZWNJ, ZWJ, Word Joiner
    if (cp == 0x200B or cp == 0x200C or cp == 0x200D or cp == 0x2060) return true;
    if (cp == 0xFEFF) return true; // BOM / ZWNBSP

    // Variation selectors supplement
    if (cp >= 0xE0100 and cp <= 0xE01EF) return true;

    return false;
}

/// Check if a codepoint is wide (displays as 2 columns)
fn isWide(cp: u21) bool {
    // CJK Unified Ideographs and related ranges
    if (cp >= 0x1100 and cp <= 0x115F) return true; // Hangul Jamo (wide consonants)
    if (cp >= 0x2329 and cp <= 0x232A) return true; // CJK angle brackets
    if (cp >= 0x2E80 and cp <= 0x303E) return true; // CJK Radicals, Kangxi, ideographic
    if (cp >= 0x3041 and cp <= 0x33BF) return true; // Hiragana, Katakana, Bopomofo, CJK compat
    if (cp >= 0x3400 and cp <= 0x4DBF) return true; // CJK Unified Ideographs Extension A
    if (cp >= 0x4E00 and cp <= 0x9FFF) return true; // CJK Unified Ideographs
    if (cp >= 0xA000 and cp <= 0xA4CF) return true; // Yi
    if (cp >= 0xAC00 and cp <= 0xD7AF) return true; // Hangul Syllables
    if (cp >= 0xF900 and cp <= 0xFAFF) return true; // CJK Compatibility Ideographs
    if (cp >= 0xFE10 and cp <= 0xFE19) return true; // Vertical forms
    if (cp >= 0xFE30 and cp <= 0xFE6F) return true; // CJK Compatibility Forms
    if (cp >= 0xFF01 and cp <= 0xFF60) return true; // Fullwidth ASCII
    if (cp >= 0xFFE0 and cp <= 0xFFE6) return true; // Fullwidth signs

    // Supplementary CJK
    if (cp >= 0x1F000 and cp <= 0x1F02F) return true; // Mahjong Tiles
    if (cp >= 0x1F030 and cp <= 0x1F09F) return true; // Domino Tiles
    if (cp >= 0x1F300 and cp <= 0x1F5FF) return true; // Miscellaneous Symbols and Pictographs
    if (cp >= 0x1F600 and cp <= 0x1F64F) return true; // Emoticons
    if (cp >= 0x1F680 and cp <= 0x1F6FF) return true; // Transport and Map Symbols
    if (cp >= 0x1F900 and cp <= 0x1F9FF) return true; // Supplemental Symbols and Pictographs
    if (cp >= 0x1FA00 and cp <= 0x1FA6F) return true; // Chess Symbols
    if (cp >= 0x1FA70 and cp <= 0x1FAFF) return true; // Symbols and Pictographs Extended-A
    if (cp >= 0x20000 and cp <= 0x2FA1F) return true; // CJK Extensions B-F, Compat Supp

    return false;
}

pub const Utf8DecodeResult = struct { cp: u21, len: u3 };

/// Decode a single UTF-8 codepoint from bytes. Returns the codepoint and byte length.
pub fn utf8Decode(bytes: []const u8) Utf8DecodeResult {
    if (bytes.len == 0) return .{ .cp = 0, .len = 0 };

    const first = bytes[0];

    if (first < 0x80) {
        return .{ .cp = first, .len = 1 };
    } else if (first < 0xC0) {
        // Invalid continuation byte - treat as replacement char
        return .{ .cp = 0xFFFD, .len = 1 };
    } else if (first < 0xE0) {
        if (bytes.len < 2) return .{ .cp = 0xFFFD, .len = 1 };
        const cp = (@as(u21, first & 0x1F) << 6) | @as(u21, bytes[1] & 0x3F);
        return .{ .cp = cp, .len = 2 };
    } else if (first < 0xF0) {
        if (bytes.len < 3) return .{ .cp = 0xFFFD, .len = 1 };
        const cp = (@as(u21, first & 0x0F) << 12) |
            (@as(u21, bytes[1] & 0x3F) << 6) |
            @as(u21, bytes[2] & 0x3F);
        return .{ .cp = cp, .len = 3 };
    } else if (first < 0xF8) {
        if (bytes.len < 4) return .{ .cp = 0xFFFD, .len = 1 };
        const cp = (@as(u21, first & 0x07) << 18) |
            (@as(u21, bytes[1] & 0x3F) << 12) |
            (@as(u21, bytes[2] & 0x3F) << 6) |
            @as(u21, bytes[3] & 0x3F);
        return .{ .cp = cp, .len = 4 };
    }

    return .{ .cp = 0xFFFD, .len = 1 };
}

/// Calculate the display width of a UTF-8 string
pub fn stringWidth(str: []const u8) usize {
    var width: usize = 0;
    var i: usize = 0;
    while (i < str.len) {
        const decoded = utf8Decode(str[i..]);
        if (decoded.len == 0) break;
        width += codePointWidth(decoded.cp);
        i += decoded.len;
    }
    return width;
}

/// Get the byte length of a UTF-8 character starting at the given byte
pub fn utf8ByteLen(first_byte: u8) u3 {
    if (first_byte < 0x80) return 1;
    if (first_byte < 0xC0) return 1; // continuation byte (invalid start)
    if (first_byte < 0xE0) return 2;
    if (first_byte < 0xF0) return 3;
    if (first_byte < 0xF8) return 4;
    return 1; // invalid
}

test "ascii width" {
    try std.testing.expectEqual(@as(u2, 1), codePointWidth('A'));
    try std.testing.expectEqual(@as(u2, 1), codePointWidth(' '));
    try std.testing.expectEqual(@as(u2, 1), codePointWidth('~'));
}

test "cjk wide" {
    try std.testing.expectEqual(@as(u2, 2), codePointWidth(0x4E2D)); // 中
    try std.testing.expectEqual(@as(u2, 2), codePointWidth(0x6587)); // 文
    try std.testing.expectEqual(@as(u2, 2), codePointWidth(0xFF01)); // ！(fullwidth)
}

test "combining zero width" {
    try std.testing.expectEqual(@as(u2, 0), codePointWidth(0x0300)); // combining grave
    try std.testing.expectEqual(@as(u2, 0), codePointWidth(0x200B)); // zero width space
    try std.testing.expectEqual(@as(u2, 0), codePointWidth(0xFE0F)); // variation selector
}

test "emoji wide" {
    try std.testing.expectEqual(@as(u2, 2), codePointWidth(0x1F600)); // 😀
    try std.testing.expectEqual(@as(u2, 2), codePointWidth(0x1F680)); // 🚀
}

test "string width" {
    try std.testing.expectEqual(@as(usize, 5), stringWidth("hello"));
    try std.testing.expectEqual(@as(usize, 2), stringWidth("中")); // 3 bytes, 2 width
}

test "utf8 decode" {
    const result = utf8Decode("A");
    try std.testing.expectEqual(@as(u21, 'A'), result.cp);
    try std.testing.expectEqual(@as(u3, 1), result.len);

    // 中 = U+4E2D = E4 B8 AD
    const cn = utf8Decode(&[_]u8{ 0xE4, 0xB8, 0xAD });
    try std.testing.expectEqual(@as(u21, 0x4E2D), cn.cp);
    try std.testing.expectEqual(@as(u3, 3), cn.len);
}
