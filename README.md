# zbase

[![CI](https://github.com/stormogulen/zbase/actions/workflows/main.yml/badge.svg)](https://github.com/stormogulen/zbase/actions/workflows/main.yml)
[![Zig](https://img.shields.io/badge/zig-0.16.0%20%7C%200.17.1-orange)](https://ziglang.org/)

Compile-time alphabets and zero-allocation radix codecs for Zig 0.16 and 0.17.

<!-- zig-snippet: quick-start -->
```zig
const zbase = @import("zbase");

test "encode and decode" {
    var buf: [zbase.base58.encodedLenMax(12)]u8 = undefined;
    const text = try zbase.base58.encode(&buf, "Hello World!");
    try std.testing.expectEqualStrings("2NEpo7TZRRrLZSi2U", text);

    var out: [12]u8 = undefined;
    try std.testing.expectEqualStrings("Hello World!", try zbase.base58.decode(&out, text));
}

/// Your own alphabet, checked at compile time.
const Base32Lower = zbase.Codec("0123456789abcdefghjkmnpqrstvwxyz", .{ .sort_preserving = true });

/// Encoded at compile time: a `*const [10]u8`.
const literal = zbase.crockford32.comptimeEncode("foobar");
```

Alphabets are checked at comptime: 2..256 symbols, no duplicates, and with
`.sort_preserving` strictly ascending (power-of-two bases only — big-number
encodings change length with leading zeros, so it would be a false promise).

| Alphabet size | Strategy | Cost | Canonical form |
|---|---|---|---|
| power of two (hex, Base32, Base64) | MSB-first bit packing, whole lcm(8, bits)-bit groups at a time | O(n) | strict: trailing bits must be zero |
| anything else (Base58, Base62) | big-number base conversion | O(n²) | leading zero bytes ↔ leading `alphabet[0]` |

No padding, no allocation: you pass the buffer, you get back the written slice.
Errors: `NoSpaceLeft`, `InvalidCharacter`, `InvalidLength`, `NonCanonical`.

Presets: `hex`, `hex_upper`, `base32`, `crockford32` (strict, as in zid),
`base64`, `base64url`, `base58`, `base62`.

## Numbers

`zig build bench -Doptimize=ReleaseFast` (x86-64 Linux, best of 7 runs):

| Codec | Input | Encode | Decode |
|---|---:|---:|---:|
| hex | 4 KiB | 0.34 ns/B | 0.49 ns/B |
| base32 | 4 KiB | 0.35 ns/B | 0.49 ns/B |
| base64 | 4 KiB | 0.32 ns/B | 0.40 ns/B |
| crockford32 | 16 B | 0.43 ns/B | 0.60 ns/B |
| base58 | 32 B | 18 ns/B | 9.3 ns/B |

Bit packing converts whole groups (5 bytes ↔ 8 characters for Base32, 3 ↔ 4
for Base64) with every shift known at compile time, and only the last
partial group goes bit by bit. That made the power-of-two codecs 4–5×
faster than converting everything bit by bit (base32 encode: 1.6 → 0.35
ns/B, decode: 1.6 → 0.49 ns/B). A test checks the grouped code against
the bit-at-a-time version on random input, including which corrupted
inputs each one rejects.

Base58 is quadratic in the input length by nature, so it is meant for
short values such as ids and hashes.

## Next steps

- C library (`libzbase.a` + `zbase.h`), kept in a separate package like zid-c.
- Let zid depend on `zbase.crockford32`.
- Benchmark on aarch64 (macOS).

`zig build test` · `zig build bench -Doptimize=ReleaseFast`
