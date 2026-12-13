//! Encode and decode throughput for the presets.
//!
//!     zig build bench -Doptimize=ReleaseFast
//!
//! Input is fixed pseudo-random bytes from a seeded PRNG. Every timing is
//! the best of several runs, reported as nanoseconds per input byte.

const std = @import("std");
const zbase = @import("zbase");

const runs = 7;

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    var stdout_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buf);
    const out = &stdout.interface;

    try out.print("{s:<12} {s:>8} {s:>14} {s:>14}\n", .{ "codec", "bytes", "encode ns/B", "decode ns/B" });
    try measure(io, out, "hex", zbase.hex, 4096, 200);
    try measure(io, out, "base32", zbase.base32, 4096, 200);
    try measure(io, out, "base64", zbase.base64, 4096, 200);
    try measure(io, out, "crockford32", zbase.crockford32, 16, 50_000);
    try measure(io, out, "base58", zbase.base58, 32, 20_000);
    try out.flush();
}

fn measure(io: std.Io, out: *std.Io.Writer, name: []const u8, comptime C: type, comptime len: usize, rounds: usize) !void {
    var src: [len]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x2BA5E);
    prng.random().bytes(&src);

    var encoded: [C.encodedLenMax(len)]u8 = undefined;
    var decoded: [len]u8 = undefined;
    const text = try C.encode(&encoded, &src);

    var best_encode: i96 = std.math.maxInt(i96);
    var best_decode: i96 = std.math.maxInt(i96);
    for (0..runs) |_| {
        var start = std.Io.Clock.awake.now(io);
        for (0..rounds) |_| {
            std.mem.doNotOptimizeAway(&src);
            const e = try C.encode(&encoded, &src);
            std.mem.doNotOptimizeAway(e.ptr);
        }
        best_encode = @min(best_encode, start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);

        start = std.Io.Clock.awake.now(io);
        for (0..rounds) |_| {
            std.mem.doNotOptimizeAway(text.ptr);
            const d = try C.decode(&decoded, text);
            std.mem.doNotOptimizeAway(d.ptr);
        }
        best_decode = @min(best_decode, start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
    }
    if (!std.mem.eql(u8, &src, &decoded)) return error.RoundTripMismatch;

    const total: f64 = @floatFromInt(rounds * len);
    try out.print("{s:<12} {d:>8} {d:>14.3} {d:>14.3}\n", .{
        name,
        len,
        @as(f64, @floatFromInt(best_encode)) / total,
        @as(f64, @floatFromInt(best_decode)) / total,
    });
}
