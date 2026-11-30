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
        _ = s;
        _ = role;
        _ = speed;
        return .{ .damping_ratio = 0, .stiffness = 0 };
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

    /// Opacity (`3`) and RGBA background channels (`7..10`) never overshoot.
    pub fn isEffectChannel(index: usize) bool {
        _ = index;
        return false;
    }
};
