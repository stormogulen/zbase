# Changelog

## Unreleased

### Added
- Builds and passes its tests on Zig 0.16.0 and 0.17.1.
- `Codec(alphabet, options)`: alphabets checked at comptime, zero-allocation
  encode and decode, strict canonical decoding.
- Presets: `hex`, `hex_upper`, `base32`, `crockford32`, `base64`,
  `base64url`, `base58`, `base62`.
- Power-of-two codecs convert whole lcm(8, bits)-bit groups at a time,
  checked against a bit-at-a-time reference.
- `zig build bench`: encode and decode throughput.
- `readme_test.zig`: every Zig block in the README is compiled, run and
  compared with the README text.
