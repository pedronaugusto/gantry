//! How much a file's names may outgrow its text.

/// What building a file's names fails with: a file without room for them, or
/// memory.
pub const Error = error{ SourceTooLarge, OutOfMemory };

/// The bytes of names recovery may still build from one file. A list spells
/// its prefix once and names it with every member (`use a::{b, c}`, `from a
/// import b, c`), so names can outgrow the text by the square of its length;
/// a file's are held to a multiple of it, several times what the densest
/// list written for people takes.
pub const Room = struct {
    left: usize,

    /// Bytes of names for each byte of text.
    const per_byte = 64;
    /// Allowed whatever the text's length.
    const least = 16 * 1024;

    pub fn of(text: []const u8) Room {
        return .{ .left = least +| text.len *| per_byte };
    }
    /// Counts `bytes` more, or is false when the file has no room for them.
    pub fn holds(room: *Room, bytes: usize) bool {
        if (bytes > room.left) return false;
        room.left -= bytes;
        return true;
    }
    /// `holds`, as the error a source file without room fails with.
    pub fn take(room: *Room, bytes: usize) error{SourceTooLarge}!void {
        if (!room.holds(bytes)) return error.SourceTooLarge;
    }
};
