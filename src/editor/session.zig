//! an open project and its history: a gesture previews its ops, each preview replacing the last, then commits
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const apply_zig = @import("apply.zig");
const Op = apply_zig.Op;
const Change = apply_zig.Change;

const Error = base.Error;

/// session.lua. every op given is copied: the history holds ops, never copies of the document
pub const Session = struct {
    gpa: Allocator,
    doc: Doc,
    /// a set of ids, of the notes and events of the line being edited
    selection: std.AutoArrayHashMapUnmanaged(Id, void) = .empty,
    /// the line being edited
    line: ?Id,
    active: bool = false,
    /// the running gesture's ops and what takes them back
    held: []const Op = &.{},
    back: []const Op = &.{},
    undone: std.ArrayList([]const Op) = .empty,
    redone: std.ArrayList([]const Op) = .empty,
    log: std.ArrayList(Change) = .empty,
    touched: apply_zig.Dirty = .empty,
    told: ?[]const Op = null,

    /// owns the document from here, its first line the one edited
    pub fn init(gpa: Allocator, doc: Doc) Session {
        _ = .{ gpa, doc };
        @panic("unported");
    }

    pub fn deinit(self: *Session) void {
        _ = self;
        @panic("unported");
    }

    /// the ops over the document as it was before the gesture
    pub fn preview(self: *Session, ops: []const Op) Error!void {
        _ = .{ self, ops };
        @panic("unported");
    }

    pub fn cancel(self: *Session) Error!void {
        _ = self;
        @panic("unported");
    }

    /// ends the gesture as one step, of ops when given instead of the last preview
    pub fn commit(self: *Session, ops: ?[]const Op) Error!void {
        _ = .{ self, ops };
        @panic("unported");
    }

    pub fn undo(self: *Session) Error!void {
        _ = self;
        @panic("unported");
    }

    pub fn redo(self: *Session) Error!void {
        _ = self;
        @panic("unported");
    }

    pub fn canUndo(self: *const Session) bool {
        _ = self;
        @panic("unported");
    }

    pub fn canRedo(self: *const Session) bool {
        _ = self;
        @panic("unported");
    }

    /// ops from elsewhere, under a running gesture and outside the history. the edited line passes to its
    /// neighbour when it goes
    pub fn remote(self: *Session, ops: []const Op) Error!void {
        _ = .{ self, ops };
        @panic("unported");
    }

    /// line stays the one edited when null
    pub fn select(self: *Session, ids: []const Id, line: ?Id) Allocator.Error!void {
        _ = .{ self, ids, line };
        @panic("unported");
    }

    /// the selection sorted by text, valid until the next call
    pub fn selected(self: *Session) Allocator.Error![]const Id {
        _ = self;
        @panic("unported");
    }

    /// another document in place of this one, owned from here and logged as reset: no gesture, no history
    pub fn load(self: *Session, doc: Doc) void {
        _ = .{ self, doc };
        @panic("unported");
    }

    /// whether a gesture runs
    pub fn busy(self: *const Session) bool {
        _ = self;
        @panic("unported");
    }

    /// since the last call that changed the document, in order
    pub fn changes(self: *const Session) []const Change {
        _ = self;
        @panic("unported");
    }

    /// the lines to bake again after the last call, what session.lua gives `changed`
    pub fn dirty(self: *const Session) []const Id {
        _ = self;
        @panic("unported");
    }

    /// the step the last call committed (undo and redo included), what session.lua gives `heard`
    pub fn heard(self: *const Session) ?[]const Op {
        _ = self;
        @panic("unported");
    }
};
