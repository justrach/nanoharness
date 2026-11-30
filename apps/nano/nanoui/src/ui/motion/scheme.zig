//! M3-inspired Spatial vs. Effects spring physics schemes (`Standard`, `Expressive`, `Crisp`).
const Spring = @import("spring.zig").Spring;

pub const Speed = enum { fast, default, slow };
pub const Role = enum { spatial, effects };

pub const Token = struct {
    damping_ratio: f32,
    stiffness: f32,

    pub fn spring(t: Token) Spring {
        return Spring.fromRatio(t.damping_ratio, t.stiffness);
    }
};

pub const Scheme = enum {
    standard,
    expressive,
    crisp,

    pub fn token(s: Scheme, role: Role, speed: Speed) Token {
        return switch (s) {
            .standard => switch (role) {
                .spatial => switch (speed) {
                    .fast => .{ .damping_ratio = 0.9, .stiffness = 1400 },
                    .default => .{ .damping_ratio = 0.9, .stiffness = 700 },
                    .slow => .{ .damping_ratio = 0.9, .stiffness = 300 },
                },
                .effects => switch (speed) {
                    .fast => .{ .damping_ratio = 1.0, .stiffness = 3800 },
                    .default => .{ .damping_ratio = 1.0, .stiffness = 1600 },
                    .slow => .{ .damping_ratio = 1.0, .stiffness = 800 },
                },
            },
            .expressive => switch (role) {
                .spatial => switch (speed) {
                    .fast => .{ .damping_ratio = 0.6, .stiffness = 800 },
                    .default => .{ .damping_ratio = 0.8, .stiffness = 380 },
                    .slow => .{ .damping_ratio = 0.8, .stiffness = 200 },
                },
                .effects => switch (speed) {
                    .fast => .{ .damping_ratio = 1.0, .stiffness = 3800 },
                    .default => .{ .damping_ratio = 1.0, .stiffness = 1600 },
                    .slow => .{ .damping_ratio = 1.0, .stiffness = 800 },
                },
            },
            .crisp => switch (role) {
                .spatial => switch (speed) {
                    .fast => .{ .damping_ratio = 1.0, .stiffness = 2200 },
                    .default => .{ .damping_ratio = 1.0, .stiffness = 1100 },
                    .slow => .{ .damping_ratio = 1.0, .stiffness = 500 },
                },
                .effects => switch (speed) {
                    .fast => .{ .damping_ratio = 1.0, .stiffness = 4400 },
                    .default => .{ .damping_ratio = 1.0, .stiffness = 2000 },
                    .slow => .{ .damping_ratio = 1.0, .stiffness = 1000 },
                },
            },
        };
    }

    pub fn spring(s: Scheme, role: Role, speed: Speed) Spring {
        return s.token(role, speed).spring();
    }

    pub fn spatial(s: Scheme, speed: Speed) Spring {
        return s.spring(.spatial, speed);
    }

    pub fn effects(s: Scheme, speed: Speed) Spring {
        return s.spring(.effects, speed);
    }

    /// Opacity (`3`) and RGBA background channels (`7..10`) are effects that never overshoot.
    pub fn isEffectChannel(index: usize) bool {
        return index == 3 or (index >= 7 and index <= 10);
    }
};
