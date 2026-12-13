//! Every Zig code block in README.md, compiled and run.
//!
//! README.md puts `<!-- zig-snippet: NAME -->` before each Zig block.
//! This file holds the same code between a `// snippet: NAME` line and a
//! `// end snippet` line, inside just enough context to compile and run
//! it. The last test compares the two, so an example in the README can't
//! drift away from code that builds. The name `unchecked` marks a block
//! that can't be compiled here.
//!
//! To change an example: edit it here, then copy the region (without its
//! indentation) into the README. The comparison test says which one is
//! out of date.

const std = @import("std");

// ---------------------------------------------------------------- Quick start

const quick_start = struct {
    // snippet: quick-start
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
    // end snippet

    test "README: custom alphabet and comptime literal" {
        try std.testing.expectEqual(32, Base32Lower.radix);
        try std.testing.expectEqualStrings("CSQPYRK1E8", literal);
    }
};

test {
    _ = quick_start;
}

// ------------------------------------------------- README and this file agree

const readme = @embedFile("README.md");
const this_file = @embedFile("readme_test.zig");

const readme_marker = "<!-- zig-snippet: ";
const region_start = "// snippet: ";
const region_end = "// end snippet";

/// Line without a trailing '\r', so a CRLF checkout compares equal.
fn stripCr(line: []const u8) []const u8 {
    return std.mem.trimEnd(u8, line, "\r");
}

/// The region named `name` in this file, with the indentation of its
/// `// snippet:` line removed from every line. Null if there is none.
fn region(gpa: std.mem.Allocator, name: []const u8) !?[]u8 {
    var lines = std.mem.splitScalar(u8, this_file, '\n');
    while (lines.next()) |raw_line| {
        const line = stripCr(raw_line);
        const trimmed = std.mem.trimStart(u8, line, " ");
        if (!std.mem.startsWith(u8, trimmed, region_start)) continue;
        if (!std.mem.eql(u8, trimmed[region_start.len..], name)) continue;

        const indent = line.len - trimmed.len;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);

        while (lines.next()) |raw_body| {
            const body = stripCr(raw_body);
            if (std.mem.eql(u8, std.mem.trimStart(u8, body, " "), region_end)) {
                return try out.toOwnedSlice(gpa);
            }
            if (body.len > 0) {
                if (body.len < indent or !std.mem.allEqual(u8, body[0..indent], ' ')) {
                    return error.RegionLineLessIndentedThanItsMarker;
                }
                try out.appendSlice(gpa, body[indent..]);
            }
            try out.append(gpa, '\n');
        }
        return error.RegionWithoutEnd;
    }
    return null;
}

test "README: every Zig block matches its region in this file" {
    const gpa = std.testing.allocator;

    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);

    var lines = std.mem.splitScalar(u8, readme, '\n');
    var pending_name: ?[]const u8 = null;
    var line_number: usize = 0;

    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = stripCr(raw_line);

        if (std.mem.startsWith(u8, line, readme_marker)) {
            const rest = line[readme_marker.len..];
            const end = std.mem.indexOf(u8, rest, " -->") orelse return error.MalformedMarker;
            pending_name = rest[0..end];
            continue;
        }
        if (!std.mem.eql(u8, line, "```zig")) continue;

        const name = pending_name orelse {
            std.debug.print("README.md:{d}: Zig block without a `{s}NAME -->` line before it\n", .{ line_number, readme_marker });
            return error.UnmarkedReadmeBlock;
        };
        pending_name = null;

        var block: std.ArrayList(u8) = .empty;
        defer block.deinit(gpa);
        while (lines.next()) |raw_body| {
            line_number += 1;
            const body = stripCr(raw_body);
            if (std.mem.eql(u8, body, "```")) break;
            try block.appendSlice(gpa, body);
            try block.append(gpa, '\n');
        }

        if (std.mem.eql(u8, name, "unchecked")) continue;
        for (names.items) |seen| {
            if (std.mem.eql(u8, seen, name)) return error.DuplicateSnippetName;
        }
        try names.append(gpa, name);

        const expected = try region(gpa, name) orelse {
            std.debug.print("README.md:{d}: no `{s}{s}` region in readme_test.zig\n", .{ line_number, region_start, name });
            return error.MissingRegion;
        };
        defer gpa.free(expected);

        std.testing.expectEqualStrings(expected, block.items) catch |err| {
            std.debug.print("README.md block `{s}` differs from its region in readme_test.zig\n", .{name});
            return err;
        };
    }

    // The other direction: every region here is shown in the README.
    var file_lines = std.mem.splitScalar(u8, this_file, '\n');
    while (file_lines.next()) |raw_line| {
        const trimmed = std.mem.trimStart(u8, stripCr(raw_line), " ");
        if (!std.mem.startsWith(u8, trimmed, region_start)) continue;
        const name = trimmed[region_start.len..];
        for (names.items) |seen| {
            if (std.mem.eql(u8, seen, name)) break;
        } else {
            std.debug.print("readme_test.zig: region `{s}` isn't in README.md\n", .{name});
            return error.RegionNotInReadme;
        }
    }

    try std.testing.expect(names.items.len > 0);
}
