const std = @import("std");

/// RGB color with 8 bits per channel
pub const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,

    pub fn init(r: u8, g: u8, b: u8) Rgb {
        return .{ .r = r, .g = g, .b = b };
    }

    pub fn eql(self: Rgb, other: Rgb) bool {
        return self.r == other.r and self.g == other.g and self.b == other.b;
    }

    /// Convert to OKLab color space for perceptual operations
    pub fn toOkLab(self: Rgb) OkLab {
        return OkLab.fromRgb(self.r, self.g, self.b);
    }
};

/// OKLab color space for perceptual color operations
/// https://bottosson.github.io/posts/oklab/
pub const OkLab = struct {
    l: f32, // Lightness [0, 1]
    a: f32, // Green-red axis
    b: f32, // Blue-yellow axis

    /// Convert from sRGB to OKLab
    pub fn fromRgb(r: u8, g: u8, b: u8) OkLab {
        // Convert to linear RGB
        const lr = srgbToLinear(@as(f32, @floatFromInt(r)) / 255.0);
        const lg = srgbToLinear(@as(f32, @floatFromInt(g)) / 255.0);
        const lb = srgbToLinear(@as(f32, @floatFromInt(b)) / 255.0);

        // Convert to LMS
        const l_ = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb;
        const m_ = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb;
        const s_ = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb;

        const l_cubed = std.math.cbrt(l_);
        const m_cubed = std.math.cbrt(m_);
        const s_cubed = std.math.cbrt(s_);

        return OkLab{
            .l = 0.2104542553 * l_cubed + 0.7936177850 * m_cubed - 0.0040720468 * s_cubed,
            .a = 1.9779984951 * l_cubed - 2.4285922050 * m_cubed + 0.4505937099 * s_cubed,
            .b = 0.0259040371 * l_cubed + 0.7827717662 * m_cubed - 0.8086757660 * s_cubed,
        };
    }

    /// Convert from OKLab to sRGB
    pub fn toRgb(self: OkLab) Rgb {
        const l_ = self.l + 0.3963377774 * self.a + 0.2158037573 * self.b;
        const m_ = self.l - 0.1055613458 * self.a - 0.0638541728 * self.b;
        const s_ = self.l - 0.0894841775 * self.a - 1.2914855480 * self.b;

        const l = l_ * l_ * l_;
        const m = m_ * m_ * m_;
        const s = s_ * s_ * s_;

        const r_linear = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s;
        const g_linear = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s;
        const b_linear = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s;

        return Rgb{
            .r = @intFromFloat(std.math.clamp(linearToSrgb(r_linear) * 255.0, 0.0, 255.0)),
            .g = @intFromFloat(std.math.clamp(linearToSrgb(g_linear) * 255.0, 0.0, 255.0)),
            .b = @intFromFloat(std.math.clamp(linearToSrgb(b_linear) * 255.0, 0.0, 255.0)),
        };
    }

    /// Calculate perceptual contrast between two colors
    /// Returns a value where higher = more contrast
    pub fn contrast(self: OkLab, other: OkLab) f32 {
        const dl = self.l - other.l;
        const da = self.a - other.a;
        const db = self.b - other.b;
        return @sqrt(dl * dl + da * da + db * db);
    }

    /// Blend two colors in OKLab space (perceptually uniform)
    pub fn blend(self: OkLab, other: OkLab, t: f32) OkLab {
        return OkLab{
            .l = self.l + (other.l - self.l) * t,
            .a = self.a + (other.a - self.a) * t,
            .b = self.b + (other.b - self.b) * t,
        };
    }

    /// Lighten the color by a factor (0-1)
    pub fn lighten(self: OkLab, amount: f32) OkLab {
        return OkLab{
            .l = std.math.clamp(self.l + amount, 0.0, 1.0),
            .a = self.a,
            .b = self.b,
        };
    }

    /// Darken the color by a factor (0-1)
    pub fn darken(self: OkLab, amount: f32) OkLab {
        return OkLab{
            .l = std.math.clamp(self.l - amount, 0.0, 1.0),
            .a = self.a,
            .b = self.b,
        };
    }
};

/// Convert sRGB component to linear
fn srgbToLinear(x: f32) f32 {
    if (x <= 0.04045) {
        return x / 12.92;
    }
    return std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
}

/// Convert linear to sRGB component
fn linearToSrgb(x: f32) f32 {
    if (x <= 0.0031308) {
        return x * 12.92;
    }
    return 1.055 * std.math.pow(f32, x, 1.0 / 2.4) - 0.055;
}

/// Theme colors for the editor
pub const Theme = struct {
    // Editor colors
    background: Rgb,
    foreground: Rgb,
    cursor: Rgb,
    selection: Rgb,

    // UI colors
    status_bg: Rgb,
    status_fg: Rgb,
    line_number: Rgb,
    line_number_active: Rgb,

    // Gutter
    gutter_bg: Rgb,

    // Syntax (for future use)
    keyword: Rgb,
    string: Rgb,
    comment: Rgb,
    number: Rgb,

    pub const dark = Theme{
        .background = Rgb.init(30, 30, 46), // Dark blue-gray
        .foreground = Rgb.init(205, 214, 244), // Light text
        .cursor = Rgb.init(245, 224, 220), // Cream
        .selection = Rgb.init(88, 91, 112), // Muted selection

        .status_bg = Rgb.init(49, 50, 68), // Slightly lighter than bg
        .status_fg = Rgb.init(205, 214, 244),
        .line_number = Rgb.init(108, 112, 134), // Muted
        .line_number_active = Rgb.init(205, 214, 244),

        .gutter_bg = Rgb.init(30, 30, 46),

        .keyword = Rgb.init(203, 166, 247), // Purple
        .string = Rgb.init(166, 227, 161), // Green
        .comment = Rgb.init(108, 112, 134), // Gray
        .number = Rgb.init(250, 179, 135), // Orange
    };

    pub const light = Theme{
        .background = Rgb.init(239, 241, 245), // Light gray
        .foreground = Rgb.init(76, 79, 105), // Dark text
        .cursor = Rgb.init(220, 138, 120), // Coral
        .selection = Rgb.init(172, 176, 190), // Light selection

        .status_bg = Rgb.init(204, 208, 218),
        .status_fg = Rgb.init(76, 79, 105),
        .line_number = Rgb.init(140, 143, 161),
        .line_number_active = Rgb.init(76, 79, 105),

        .gutter_bg = Rgb.init(239, 241, 245),

        .keyword = Rgb.init(136, 57, 239), // Purple
        .string = Rgb.init(64, 160, 43), // Green
        .comment = Rgb.init(140, 143, 161), // Gray
        .number = Rgb.init(223, 142, 29), // Orange
    };

    /// Classic theme (like MS-DOS Edit)
    pub const classic = Theme{
        .background = Rgb.init(0, 0, 170), // Blue
        .foreground = Rgb.init(255, 255, 255), // White
        .cursor = Rgb.init(255, 255, 0), // Yellow
        .selection = Rgb.init(0, 170, 170), // Cyan

        .status_bg = Rgb.init(0, 170, 170), // Cyan
        .status_fg = Rgb.init(0, 0, 0), // Black
        .line_number = Rgb.init(170, 170, 170),
        .line_number_active = Rgb.init(255, 255, 255),

        .gutter_bg = Rgb.init(0, 0, 128),

        .keyword = Rgb.init(255, 255, 255),
        .string = Rgb.init(255, 255, 0),
        .comment = Rgb.init(170, 170, 170),
        .number = Rgb.init(255, 85, 85),
    };
};

// Tests
test "rgb to oklab roundtrip" {
    const original = Rgb.init(128, 64, 192);
    const oklab = original.toOkLab();
    const back = oklab.toRgb();

    // Allow small rounding errors
    try std.testing.expect(@abs(@as(i16, original.r) - @as(i16, back.r)) <= 1);
    try std.testing.expect(@abs(@as(i16, original.g) - @as(i16, back.g)) <= 1);
    try std.testing.expect(@abs(@as(i16, original.b) - @as(i16, back.b)) <= 1);
}

test "oklab contrast" {
    const white = OkLab.fromRgb(255, 255, 255);
    const black = OkLab.fromRgb(0, 0, 0);
    const gray = OkLab.fromRgb(128, 128, 128);

    // White vs black should have high contrast
    const wb_contrast = white.contrast(black);
    const wg_contrast = white.contrast(gray);

    try std.testing.expect(wb_contrast > wg_contrast);
}
