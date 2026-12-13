//! zbase — compile-time alphabets and zero-allocation radix codecs.
//!
//!     const b58 = zbase.base58;
//!     var buf: [b58.encodedLenMax(12)]u8 = undefined;
//!     const text = try b58.encode(&buf, "Hello World!"); // "2NEpo7TZRRrLZSi2U"
//!
//! The alphabet is validated at comptime (no duplicates, optional ordering)
//! and the reverse lookup table is generated into .rodata. Two strategies are
//! picked at comptime from the alphabet size:
//!
//!   * power-of-two bases (hex, Base32, Base64): MSB-first bit packing, O(n).
//!     Decoding is strict: unused trailing bits must be zero, so every byte
//!     string has exactly one encoding.
//!   * other bases (Base58, Base62): big-number base conversion, O(n^2), with
//!     leading zero bytes kept as leading `alphabet[0]` characters
//!     (Bitcoin convention). Canonical by construction.
//!
//! No padding characters, no allocation; callers pass the output buffer.

const std = @import("std");

pub const Options = struct {
    /// Require the alphabet to be strictly ascending in byte order. For
    /// power-of-two bases this guarantees that equal-length inputs encode to
    /// strings that sort the same way as the inputs (zid relies on this).
    sort_preserving: bool = false,
};

pub const EncodeError = error{
    /// `dest` is too short. `encodedLenMax(src.len)` bytes is always enough.
    NoSpaceLeft,
};

pub const DecodeError = error{
    /// A byte of the input is not in the alphabet.
    InvalidCharacter,
    /// Bit packing only: no byte string encodes to this many characters.
    InvalidLength,
    /// Bit packing only: the unused bits of the last character are not
    /// zero, so the input is not the one encoding of any byte string.
    NonCanonical,
    /// `dest` is too short. `decodedLenMax(src.len)` bytes is always enough.
    NoSpaceLeft,
};

/// A codec for `alphabet_`, where digit value `i` is `alphabet_[i]`.
///
/// Compile errors: fewer than 2 or more than 256 characters, a repeated
/// character, or `options.sort_preserving` with an alphabet that is not
/// strictly ascending or whose size is not a power of two.
pub fn Codec(comptime alphabet_: []const u8, comptime options: Options) type {
    comptime validate(alphabet_, options);
    const base: u32 = alphabet_.len;
    const is_pow2 = std.math.isPowerOfTwo(base);

    return struct {
        /// The alphabet, as an array.
        pub const alphabet: [base]u8 = alphabet_[0..base].*;
        /// Number of symbols.
        pub const radix = base;
        /// How bytes become characters; chosen from the alphabet size.
        pub const strategy: Strategy = if (is_pow2) .bit_packing else .big_number;

        /// Digit values fit in a u8, except that a 256-symbol alphabet uses
        /// every byte value and needs one more for the "invalid" marker.
        const Digit = if (base == 256) u16 else u8;
        const invalid: Digit = std.math.maxInt(Digit);

        /// Reverse lookup: byte -> digit value, or `invalid`.
        const decode_table: [256]Digit = blk: {
            var t: [256]Digit = @splat(invalid);
            for (alphabet_, 0..) |c, i| t[c] = i;
            break :blk t;
        };

        const bits: comptime_int = std.math.log2_int(u32, base); // pow2 only
        const mask: u32 = (1 << bits) - 1;

        // Fixed-point (16.16) ratios for the big-number length bounds.
        const chars_per_byte: u64 = @intFromFloat(@ceil(@log(256.0) / @log(@as(f64, base)) * 65536.0));

        /// Upper bound on the encoded length of `n` bytes (exact for power-of-two bases).
        pub fn encodedLenMax(n: usize) usize {
            return switch (strategy) {
                .bit_packing => (n * 8 + bits - 1) / bits,
                .big_number => @intCast((@as(u64, n) * chars_per_byte + 0xFFFF) >> 16),
            };
        }

        /// Upper bound on the decoded length of `m` characters (exact for
        /// valid power-of-two input).
        pub fn decodedLenMax(m: usize) usize {
            return switch (strategy) {
                .bit_packing => m * bits / 8,
                // Each leading alphabet[0] decodes to a whole byte, so `m` is the only safe bound.
                .big_number => m,
            };
        }

        /// Encode `src` into `dest`; returns the written prefix of `dest`.
        /// On error, the contents of `dest` are unspecified.
        pub fn encode(dest: []u8, src: []const u8) EncodeError![]u8 {
            return switch (strategy) {
                .bit_packing => encodePacked(dest, src),
                .big_number => encodeBig(dest, src),
            };
        }

        /// Decode `src` into `dest`; returns the written prefix of `dest`.
        /// On error, the contents of `dest` are unspecified.
        pub fn decode(dest: []u8, src: []const u8) DecodeError![]u8 {
            return switch (strategy) {
                .bit_packing => decodePacked(dest, src),
                .big_number => decodeBig(dest, src),
            };
        }

        /// Encode a comptime-known input into a fixed-size array.
        pub fn comptimeEncode(comptime src: []const u8) *const [comptimeEncoded(src).len]u8 {
            const encoded = comptime comptimeEncoded(src);
            return encoded[0..encoded.len];
        }

        /// Runs `encode` once per `src`: the return type and the body above
        /// both call this, and comptime calls with equal arguments are memoized.
        fn comptimeEncoded(comptime src: []const u8) []const u8 {
            const result = comptime blk: {
                @setEvalBranchQuota(10_000 + src.len * src.len * 20);
                var buf: [encodedLenMax(src.len)]u8 = undefined;
                // `buf` has encodedLenMax(src.len) bytes, which always fits.
                const out = encode(&buf, src) catch unreachable;
                break :blk out[0..out.len].*;
            };
            return &result;
        }

        // ---- power-of-two bases -------------------------------------------
        //
        // Whole groups of lcm(8, bits) bits (5 bytes <-> 8 chars for Base32,
        // 3 <-> 4 for Base64, 1 <-> 2 for hex) are converted with every shift
        // known at compile time. Groups start on byte and character
        // boundaries, so the remaining partial group is independent and goes
        // through the bit-at-a-time reference code, which is also what the
        // tests compare the grouped code against.

        const group_bits: comptime_int = if (is_pow2) std.math.lcm(8, bits) else 8;
        const group_bytes = group_bits / 8;
        const group_chars = group_bits / bits;
        const GroupInt = @Int(.unsigned, group_bits);

        fn encodePacked(dest: []u8, src: []const u8) EncodeError![]u8 {
            const len = encodedLenMax(src.len);
            if (dest.len < len) return error.NoSpaceLeft;
            const groups = src.len / group_bytes;
            for (0..groups) |g| {
                const word: u64 = std.mem.readInt(GroupInt, src[g * group_bytes ..][0..group_bytes], .big);
                const chars = dest[g * group_chars ..][0..group_chars];
                inline for (chars, 0..) |*c, k| {
                    c.* = alphabet[@intCast((word >> ((group_chars - 1 - k) * bits)) & mask)];
                }
            }
            const done = groups * group_chars;
            const tail = encodePackedReference(dest[done..len], src[groups * group_bytes ..]) catch unreachable; // sized above
            std.debug.assert(done + tail.len == len);
            return dest[0..len];
        }

        fn decodePacked(dest: []u8, src: []const u8) DecodeError![]u8 {
            const len = decodedLenMax(src.len);
            if (encodedLenMax(len) != src.len) return error.InvalidLength;
            if (dest.len < len) return error.NoSpaceLeft;
            const groups = src.len / group_chars;
            for (0..groups) |g| {
                const chars = src[g * group_chars ..][0..group_chars];
                var word: u64 = 0;
                var seen: Digit = 0; // OR of all digits: an `invalid` sets bits above `bits`
                inline for (chars) |c| {
                    const v = decode_table[c];
                    seen |= v;
                    word = (word << bits) | (v & mask);
                }
                if (seen >> bits != 0) return error.InvalidCharacter;
                std.mem.writeInt(GroupInt, dest[g * group_bytes ..][0..group_bytes], @intCast(word), .big);
            }
            const done = groups * group_bytes;
            const tail = try decodePackedReference(dest[done..len], src[groups * group_chars ..]);
            std.debug.assert(done + tail.len == len);
            return dest[0..len];
        }

        /// Bit-at-a-time encoder: the reference for `encodePacked`.
        fn encodePackedReference(dest: []u8, src: []const u8) EncodeError![]u8 {
            const len = encodedLenMax(src.len);
            if (dest.len < len) return error.NoSpaceLeft;
            var acc: u32 = 0;
            var acc_bits: u5 = 0;
            var out: usize = 0;
            for (src) |byte| {
                acc = (acc << 8) | byte;
                acc_bits += 8;
                while (acc_bits >= bits) {
                    acc_bits -= bits;
                    dest[out] = alphabet[(acc >> acc_bits) & mask];
                    out += 1;
                }
                acc &= (@as(u32, 1) << acc_bits) - 1;
            }
            if (acc_bits > 0) {
                dest[out] = alphabet[(acc << (bits - acc_bits)) & mask];
                out += 1;
            }
            std.debug.assert(out == len);
            return dest[0..out];
        }

        /// Bit-at-a-time decoder: the reference for `decodePacked`.
        fn decodePackedReference(dest: []u8, src: []const u8) DecodeError![]u8 {
            const len = decodedLenMax(src.len);
            if (encodedLenMax(len) != src.len) return error.InvalidLength;
            if (dest.len < len) return error.NoSpaceLeft;
            var acc: u32 = 0;
            var acc_bits: u5 = 0;
            var out: usize = 0;
            for (src) |c| {
                const v = decode_table[c];
                if (v == invalid) return error.InvalidCharacter;
                acc = (acc << bits) | v;
                acc_bits += bits;
                if (acc_bits >= 8) {
                    acc_bits -= 8;
                    dest[out] = @truncate(acc >> acc_bits);
                    out += 1;
                }
                acc &= (@as(u32, 1) << acc_bits) - 1;
            }
            if (acc != 0) return error.NonCanonical;
            std.debug.assert(out == len);
            return dest[0..out];
        }

        // ---- other bases ----------------------------------------------------

        /// On `NoSpaceLeft`, `dest` holds raw little-endian digit values, not
        /// alphabet characters: not even a prefix of an encoding. `decodeBig`
        /// likewise leaves reversed partial bytes.
        fn encodeBig(dest: []u8, src: []const u8) EncodeError![]u8 {
            const zeros = countLeading(src, 0);
            if (dest.len < zeros) return error.NoSpaceLeft;
            // Little-endian base-`radix` digits, built in place after the zeros.
            const digits = dest[zeros..];
            var len: usize = 0;
            for (src[zeros..]) |byte| {
                var carry: u32 = byte;
                for (digits[0..len]) |*d| {
                    carry += @as(u32, d.*) << 8;
                    d.* = @intCast(carry % base);
                    carry /= base;
                }
                while (carry > 0) : (carry /= base) {
                    if (len == digits.len) return error.NoSpaceLeft;
                    digits[len] = @intCast(carry % base);
                    len += 1;
                }
            }
            std.mem.reverse(u8, digits[0..len]);
            for (digits[0..len]) |*d| d.* = alphabet[d.*];
            @memset(dest[0..zeros], alphabet[0]);
            return dest[0 .. zeros + len];
        }

        fn decodeBig(dest: []u8, src: []const u8) DecodeError![]u8 {
            const zeros = countLeading(src, alphabet[0]);
            if (dest.len < zeros) return error.NoSpaceLeft;
            const bytes = dest[zeros..];
            var len: usize = 0;
            for (src[zeros..]) |c| {
                const v = decode_table[c];
                if (v == invalid) return error.InvalidCharacter;
                var carry: u32 = v;
                for (bytes[0..len]) |*b| {
                    carry += @as(u32, b.*) * base;
                    b.* = @truncate(carry);
                    carry >>= 8;
                }
                while (carry > 0) : (carry >>= 8) {
                    if (len == bytes.len) return error.NoSpaceLeft;
                    bytes[len] = @truncate(carry);
                    len += 1;
                }
            }
            std.mem.reverse(u8, bytes[0..len]);
            @memset(dest[0..zeros], 0);
            return dest[0 .. zeros + len];
        }
    };
}

pub const Strategy = enum {
    /// Power-of-two alphabets: MSB-first bit packing, O(n), strict trailing bits.
    bit_packing,
    /// Other alphabets: big-number base conversion, O(n^2); leading zero
    /// bytes become leading `alphabet[0]` characters.
    big_number,
};

fn countLeading(s: []const u8, c: u8) usize {
    for (s, 0..) |x, i| if (x != c) return i;
    return s.len;
}

fn validate(comptime alphabet: []const u8, comptime options: Options) void {
    if (alphabet.len < 2 or alphabet.len > 256)
        @compileError(std.fmt.comptimePrint("zbase: alphabet must have 2..256 characters, got {d}", .{alphabet.len}));
    var seen: [256]bool = @splat(false);
    for (alphabet, 0..) |c, i| {
        if (seen[c]) @compileError(std.fmt.comptimePrint(
            "zbase: duplicate character '{c}' (0x{x:0>2}) at index {d}",
            .{ c, c, i },
        ));
        seen[c] = true;
    }
    if (options.sort_preserving) {
        if (!std.math.isPowerOfTwo(alphabet.len)) @compileError(
            "zbase: sort_preserving needs a power-of-two alphabet; big-number encodings " ++
                "change length with leading zeros, so string order cannot follow byte order",
        );
        for (alphabet[1..], 1..) |c, i| if (c <= alphabet[i - 1]) @compileError(std.fmt.comptimePrint(
            "zbase: sort_preserving alphabet is not ascending at index {d} ('{c}' after '{c}')",
            .{ i, c, alphabet[i - 1] },
        ));
    }
}

// ---- presets ---------------------------------------------------------------

pub const hex = Codec("0123456789abcdef", .{ .sort_preserving = true });
pub const hex_upper = Codec("0123456789ABCDEF", .{ .sort_preserving = true });
/// RFC 4648 Base32, without padding.
pub const base32 = Codec("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", .{});
/// Crockford Base32, strict: uppercase only, no I/L/O aliasing (as in zid).
pub const crockford32 = Codec("0123456789ABCDEFGHJKMNPQRSTVWXYZ", .{ .sort_preserving = true });
/// RFC 4648 Base64, without padding.
pub const base64 = Codec("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", .{});
/// RFC 4648 Base64url, without padding.
pub const base64url = Codec("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_", .{});
/// Bitcoin / IPFS Base58.
pub const base58 = Codec("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz", .{});
pub const base62 = Codec("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz", .{});

test "grouped bit packing matches the bit-at-a-time reference" {
    var prng = std.Random.DefaultPrng.init(0x6A0B);
    const rand = prng.random();
    const all_bytes = comptime blk: {
        var a: [256]u8 = undefined;
        for (&a, 0..) |*c, i| c.* = i;
        break :blk a;
    };
    inline for (.{
        Codec("01", .{}),
        Codec("0123", .{}),
        Codec("01234567", .{}),
        hex,
        base32,
        base64,
        Codec(all_bytes[0..128], .{}),
        Codec(&all_bytes, .{}),
    }) |C| {
        comptime std.debug.assert(C.strategy == .bit_packing);
        var src: [64]u8 = undefined;
        var fast: [C.encodedLenMax(64)]u8 = undefined;
        var slow: [C.encodedLenMax(64)]u8 = undefined;
        var fast_bytes: [64]u8 = undefined;
        var slow_bytes: [64]u8 = undefined;
        for (0..300) |_| {
            const n = rand.uintAtMost(usize, src.len);
            rand.bytes(src[0..n]);
            const e = try C.encode(&fast, src[0..n]);
            try std.testing.expectEqualStrings(try C.encodePackedReference(&slow, src[0..n]), e);

            // Decoding agrees too, including on which inputs are rejected.
            var text: [C.encodedLenMax(64)]u8 = undefined;
            @memcpy(text[0..e.len], e);
            if (e.len > 0 and rand.boolean()) text[rand.uintLessThan(usize, e.len)] = rand.int(u8);
            const fast_result = C.decode(&fast_bytes, text[0..e.len]);
            const slow_result = C.decodePackedReference(&slow_bytes, text[0..e.len]);
            if (slow_result) |slow_ok| {
                try std.testing.expectEqualSlices(u8, slow_ok, try fast_result);
            } else |err| {
                try std.testing.expectError(err, fast_result);
            }
        }
    }
}

test "big-number encodedLenMax is the exact digit count, at most one over" {
    // The float ratio in `chars_per_byte` must never round down. The longest
    // encoding of `n` bytes is that of `n` 0xFF bytes (no leading zeros), so
    // encoding those with room to spare gives the true maximum to check against.
    const all_bytes = comptime blk: {
        var a: [256]u8 = undefined;
        for (&a, 0..) |*c, i| c.* = i;
        break :blk a;
    };
    const max_n = 64;
    const ones: [max_n]u8 = @splat(0xFF);
    var buf: [8 * max_n]u8 = undefined;
    @setEvalBranchQuota(200_000); // 255 alphabets validated in one test body
    inline for (2..257) |b| {
        const C = Codec(all_bytes[0..b], .{});
        if (C.strategy == .big_number) {
            for (1..max_n + 1) |n| {
                const actual = (try C.encode(&buf, ones[0..n])).len;
                const bound = C.encodedLenMax(n);
                try std.testing.expect(actual <= bound);
                try std.testing.expect(bound <= actual + 1);
            }
        }
    }
}

test Codec {
    const Base36 = Codec("0123456789abcdefghijklmnopqrstuvwxyz", .{});
    var buf: [Base36.encodedLenMax(2)]u8 = undefined;
    try std.testing.expectEqualStrings("3dd", try Base36.encode(&buf, "\x11\x11"));
}

test base58 {
    var buf: [base58.encodedLenMax(12)]u8 = undefined;
    try std.testing.expectEqualStrings("2NEpo7TZRRrLZSi2U", try base58.encode(&buf, "Hello World!"));
}

test {
    _ = @import("tests.zig");
}
