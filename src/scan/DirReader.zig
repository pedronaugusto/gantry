//! Reader over an already-open directory; directory ownership stays with caller.
//! The byte limit is caller policy. A missing selected file is an I/O error.
const std = @import("std");
const aegis = @import("aegis");
const DirReader = @This();

/// The caller's directory, lent: the reader never closes it.
dir: aegis.own.Unowned(std.Io.Dir),
limit: std.Io.Limit = .unlimited,

/// aegis's whole-file read: a cancel that lands on the file's length is `Canceled`.
pub const ReadError = aegis.own.ReadFileError;

/// `path`'s bytes, on `scratch`.
pub fn read(self: DirReader, scratch: std.mem.Allocator, io: std.Io, path: []const u8) ReadError!?[]const u8 {
    const most: u64 = if (self.limit.toInt()) |bytes| bytes else std.math.maxInt(u64);
    return try aegis.own.readFile(io, self.dir.get(), path, scratch, .fromRaw(most));
}
