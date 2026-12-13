//! Behaviour tests. Short examples live next to each declaration in root.zig.

const std = @import("std");
const zbase = @import("root.zig");
const testing = std.testing;

fn expectEncode(comptime C: type, src: []const u8, expected: []const u8) !void {
    var enc: [256]u8 = undefined;
    try testing.expectEqualStrings(expected, try C.encode(&enc, src));
    var dec: [256]u8 = undefined;
    try testing.expectEqualSlices(u8, src, try C.decode(&dec, expected));
}

test "known vectors" {
    // RFC 4648 section 10 (padding stripped).
    const rfc = [_][3][]const u8{
        .{ "", "", "" },
        .{ "f", "MY", "Zg" },
        .{ "fo", "MZXQ", "Zm8" },
        .{ "foo", "MZXW6", "Zm9v" },
        .{ "foob", "MZXW6YQ", "Zm9vYg" },
        .{ "fooba", "MZXW6YTB", "Zm9vYmE" },
        .{ "foobar", "MZXW6YTBOI", "Zm9vYmFy" },
    };
    for (rfc) |v| {
        try expectEncode(zbase.base32, v[0], v[1]);
        try expectEncode(zbase.base64, v[0], v[2]);
    }
    try expectEncode(zbase.hex, "\x00\xffZ", "00ff5a");
    try expectEncode(zbase.crockford32, "foobar", "CSQPYRK1E8");
    try expectEncode(zbase.base64url, "\xfb\xff", "-_8");
    try expectEncode(zbase.base58, "Hello World!", "2NEpo7TZRRrLZSi2U");
    try expectEncode(zbase.base58, "\x00\x00\x01", "112");
    try expectEncode(zbase.base58, "\x00\x00", "11");
    try expectEncode(zbase.base58, "", "");
}

test "comptimeEncode" {
    try testing.expectEqualStrings("2NEpo7TZRRrLZSi2U", zbase.base58.comptimeEncode("Hello World!"));
    const id = zbase.crockford32.comptimeEncode("foobar");
    try testing.expectEqual(10, id.len);
}

test "strict decoding errors" {
    var buf: [64]u8 = undefined;
    try testing.expectError(error.InvalidCharacter, zbase.crockford32.decode(&buf, "CSQPYRK1EI"));
    try testing.expectError(error.InvalidCharacter, zbase.crockford32.decode(&buf, "csqpyrk1e8"));
    try testing.expectError(error.NonCanonical, zbase.crockford32.decode(&buf, "CSQPYRK1E9"));
    try testing.expectError(error.InvalidLength, zbase.base32.decode(&buf, "M"));
    try testing.expectError(error.InvalidLength, zbase.base64.decode(&buf, "Z"));
    try testing.expectError(error.InvalidCharacter, zbase.base58.decode(&buf, "0OIl"));
    try testing.expectError(error.NoSpaceLeft, zbase.hex.encode(buf[0..3], "ab"));
    try testing.expectError(error.NoSpaceLeft, zbase.base58.decode(buf[0..2], "2NEpo7TZRRrLZSi2U"));
}

fn roundTrip(comptime C: type, rand: std.Random) !void {
    var src: [80]u8 = undefined;
    var enc: [C.encodedLenMax(src.len)]u8 = undefined;
    var dec: [src.len]u8 = undefined;
    for (0..500) |_| {
        const n = rand.uintAtMost(usize, src.len);
        rand.bytes(src[0..n]);
        // Bias toward leading zeros, which the big-number path treats specially.
        if (rand.boolean()) @memset(src[0..rand.uintAtMost(usize, n)], 0);

        const e = try C.encode(&enc, src[0..n]);
        try testing.expect(e.len <= C.encodedLenMax(n));
        const d = try C.decode(&dec, e);
        try testing.expect(d.len <= C.decodedLenMax(e.len));
        try testing.expectEqualSlices(u8, src[0..n], d);
    }
}

test "round trip: all presets" {
    var prng = std.Random.DefaultPrng.init(0xBA5E);
    const rand = prng.random();
    inline for (.{ zbase.hex, zbase.hex_upper, zbase.base32, zbase.crockford32, zbase.base64, zbase.base64url, zbase.base58, zbase.base62 }) |C| {
        try roundTrip(C, rand);
    }
}

test "round trip: odd custom alphabets" {
    var prng = std.Random.DefaultPrng.init(7);
    const rand = prng.random();
    try roundTrip(zbase.Codec("01", .{ .sort_preserving = true }), rand);
    try roundTrip(zbase.Codec("abc", .{}), rand);
    try roundTrip(zbase.Codec("0123456", .{}), rand);
    const all_bytes = comptime blk: {
        var a: [256]u8 = undefined;
        for (&a, 0..) |*c, i| c.* = i;
        break :blk a;
    };
    try roundTrip(zbase.Codec(&all_bytes, .{ .sort_preserving = true }), rand);
}

test "sort preservation for equal-length inputs" {
    var prng = std.Random.DefaultPrng.init(42);
    const rand = prng.random();
    const C = zbase.crockford32;
    for (0..2000) |_| {
        var a: [16]u8 = undefined;
        var b: [16]u8 = undefined;
        rand.bytes(&a);
        rand.bytes(&b);
        if (rand.boolean()) b[0..8].* = a[0..8].*; // share prefixes sometimes
        var ea: [C.encodedLenMax(16)]u8 = undefined;
        var eb: [C.encodedLenMax(16)]u8 = undefined;
        try testing.expectEqual(
            std.mem.order(u8, &a, &b),
            std.mem.order(u8, try C.encode(&ea, &a), try C.encode(&eb, &b)),
        );
    }
}

test "fuzz: decode never crashes, and accepted input re-encodes identically" {
    try testing.fuzz({}, struct {
        fn run(_: void, smith: *testing.Smith) !void {
            var in: [64]u8 = undefined;
            const input = in[0..smith.slice(&in)];
            inline for (.{ zbase.crockford32, zbase.base64url, zbase.base58 }) |C| {
                var dec: [64]u8 = undefined;
                if (C.decode(&dec, input)) |d| {
                    var enc: [C.encodedLenMax(64)]u8 = undefined;
                    try testing.expectEqualStrings(input, try C.encode(&enc, d));
                } else |_| {}
            }
        }
    }.run, .{});
}
