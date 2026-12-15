const std = @import("std");
const assert = @import("../quirks.zig").inlineAssert;
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// A data structure where you can get stable (never copied) pointers to
/// a type that automatically grows if necessary. The values can be "put back"
/// but are expected to be put back IN ORDER.
///
/// This is implemented specifically for libuv write requests, since the
/// write requests must have a stable pointer and are guaranteed to be processed
/// in order for a single stream.
///
/// This is NOT thread safe.
pub fn SegmentedPool(comptime T: type, comptime prealloc: usize) type {
    return struct {
        const Self = @This();

        i: usize = 0,
        available: usize = prealloc,
        list: std.SegmentedList(T, prealloc) = .{ .len = prealloc },

        // Logical FIFO order can differ from physical storage after growth.
        // Moving T would invalidate pointers held by outstanding writes, so
        // only their indices are rotated. Before the first growth it is identity.
        order: ?[]usize = null,

        pub fn deinit(self: *Self, alloc: Allocator) void {
            if (self.order) |order| alloc.free(order);
            self.list.deinit(alloc);
            self.* = undefined;
        }

        /// Get the next available value out of the list. This will not
        /// grow the list.
        pub fn get(self: *Self) !*T {
            // Error to not have any
            if (self.available == 0) return error.OutOfValues;

            // The index we grab is just i % len, so we wrap around to the front.
            const i = self.i;
            self.i = (i + 1) % self.list.len;
            self.available -= 1;
            return self.list.at(if (self.order) |order| order[i] else i);
        }

        /// Get the next available value out of the list and grow the list
        /// if necessary.
        pub fn getGrow(self: *Self, alloc: Allocator) !*T {
            try self.ensureUnusedCapacity(alloc, 1);
            return try self.get();
        }

        /// Reserve an entire write before consuming values or publishing bytes.
        /// Failure leaves every outstanding pointer and the FIFO unchanged.
        pub fn ensureUnusedCapacity(self: *Self, alloc: Allocator, count: usize) !void {
            if (self.available >= count) return;
            const old_len = self.list.len;
            const occupied = old_len - self.available;
            var new_len = old_len;
            while (new_len - occupied < count) new_len = try std.math.mul(usize, new_len, 2);
            const order = try alloc.alloc(usize, new_len);
            errdefer alloc.free(order);
            try self.list.growCapacity(alloc, new_len);

            // Keep outstanding values in completion order, followed by the
            // existing free values and then the newly available storage.
            const oldest = (self.i + self.available) % old_len;
            for (order[0..old_len], 0..) |*slot, offset| {
                const index = (oldest + offset) % old_len;
                slot.* = if (self.order) |previous| previous[index] else index;
            }
            for (order[old_len..], old_len..) |*slot, index| slot.* = index;
            if (self.order) |previous| alloc.free(previous);
            self.order = order;
            self.i = occupied;
            self.available = new_len - occupied;
            self.list.len = new_len;
        }

        /// Put a value back. The value put back is expected to be the
        /// in order of get.
        pub fn put(self: *Self) void {
            self.available += 1;
            assert(self.available <= self.list.len);
        }
    };
}

test "SegmentedPool" {
    var list: SegmentedPool(u8, 2) = .{};
    defer list.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), list.available);

    // Get to capacity
    const v1 = try list.get();
    const v2 = try list.get();
    try testing.expect(v1 != v2);
    try testing.expectError(error.OutOfValues, list.get());

    // Test writing for later
    v1.* = 42;

    // Put a value back
    list.put();
    const temp = try list.get();
    try testing.expect(v1 == temp);
    try testing.expect(temp.* == 42);
    try testing.expectError(error.OutOfValues, list.get());

    // Grow
    const v3 = try list.getGrow(testing.allocator);
    try testing.expect(v1 != v3 and v2 != v3);
    _ = try list.get();
    try testing.expectError(error.OutOfValues, list.get());

    // v2 is now oldest: v1 was returned and reacquired before growth.
    list.put();
    try testing.expect(v2 == try list.get());
    try testing.expectError(error.OutOfValues, list.get());
}

test "SegmentedPool rotated growth never reuses an outstanding value" {
    var pool: SegmentedPool(u8, 4) = .{};
    defer pool.deinit(testing.allocator);
    for (0..2) |_| {
        _ = try pool.get();
        pool.put();
    }
    var pending: [8]*u8 = undefined;
    for (&pending, 0..) |*slot, index| {
        slot.* = try pool.getGrow(testing.allocator);
        slot.*.* = @intCast(index);
    }
    pool.put();
    const next = try pool.getGrow(testing.allocator);
    try testing.expectEqual(pending[0], next);
    next.* = 0xff;
    for (pending[1..], 1..) |slot, index| {
        try testing.expectEqual(@as(u8, @intCast(index)), slot.*);
    }
}

test "SegmentedPool preserves all live pointers across repeated growth and reuse" {
    const alloc = testing.allocator;
    var pool: SegmentedPool(usize, 2) = .{};
    defer pool.deinit(alloc);
    var pending: std.ArrayList(*usize) = .empty;
    defer pending.deinit(alloc);
    var next: usize = 0;
    var completed: usize = 0;
    for (0..128) |round| {
        // Exec reserves whole writes while earlier writes remain queued.
        try pool.ensureUnusedCapacity(alloc, round + 1);
        for (0..round + 1) |_| {
            const slot = try pool.getGrow(alloc);
            for (pending.items) |live| try testing.expect(live != slot);
            slot.* = next;
            next += 1;
            try pending.append(alloc, slot);
        }
        for (0..round) |_| {
            const slot = pending.orderedRemove(0);
            try testing.expectEqual(completed, slot.*);
            completed += 1;
            pool.put();
        }
        for (pending.items, completed..) |slot, expected| {
            try testing.expectEqual(expected, slot.*);
        }
    }
}

test "SegmentedPool allocation failure preserves outstanding values" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(alloc: Allocator) !void {
            var pool: SegmentedPool(usize, 2) = .{};
            defer pool.deinit(alloc);
            _ = try pool.get();
            pool.put();
            const first = try pool.get();
            const second = try pool.get();
            first.* = 1;
            second.* = 2;
            const third = pool.getGrow(alloc) catch |err| {
                try testing.expectEqual(@as(usize, 1), first.*);
                try testing.expectEqual(@as(usize, 2), second.*);
                try testing.expectError(error.OutOfValues, pool.get());
                pool.put();
                try testing.expectEqual(first, try pool.get());
                return err;
            };
            third.* = 3;
            try testing.expectEqual(@as(usize, 1), first.*);
            try testing.expectEqual(@as(usize, 2), second.*);
        }
    }.run, .{});
}
