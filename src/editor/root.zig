//! the chart editor's document, its ops, gestures, bake, checks and link, the same in the game and on the site
const std = @import("std");
const base = @import("base");

const doc = @import("doc.zig");
const time = @import("time.zig");
const ops = @import("apply.zig");
const session = @import("session.zig");
const baking = @import("bake.zig");
const checks = @import("verify.zig");
const imports = @import("import.zig");
/// the document as a .pez holds it, and back
pub const rpe = @import("rpe.zig");
/// the gestures, one function each
pub const edit = @import("edit.zig");
pub const link = @import("link.zig");

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

pub const TPB = doc.TPB;
pub const TRACKS = doc.TRACKS;
pub const CHILDREN = doc.CHILDREN;
pub const ROOTS = doc.ROOTS;
pub const LAYERED = doc.LAYERED;
pub const LAYERS = doc.LAYERS;
pub const BLANK = doc.BLANK;
pub const LEVELS = doc.LEVELS;
pub const META = doc.META;
pub const Id = doc.Id;
pub const Track = doc.Track;
pub const List = doc.List;
pub const Note = doc.Note;
pub const Ev = doc.Ev;
pub const Bpm = doc.Bpm;
pub const Line = doc.Line;
pub const Head = doc.Head;
pub const Effect = doc.Effect;
pub const Video = doc.Video;
pub const Vec = doc.Vec;
pub const Var = doc.Var;
pub const File = doc.File;
pub const Stage = doc.Stage;
pub const Item = doc.Item;
pub const Kind = doc.Kind;
pub const Audio = doc.Audio;
pub const Meta = doc.Meta;
pub const Doc = doc.Doc;
pub const Where = doc.Where;
pub const Ids = doc.Ids;
pub const head = doc.head;
pub const listOf = doc.listOf;
pub const trackOf = doc.trackOf;
pub const kindOf = doc.kindOf;
pub const isTrack = doc.isTrack;
pub const child = doc.child;
pub const idOf = doc.idOf;

pub const parse = doc.parse;
pub const write = doc.write;
pub const writeDoc = doc.writeDoc;
pub const writeItem = doc.writeItem;
pub const writeMeta = doc.writeMeta;
pub const readItem = doc.readItem;
pub const writeValue = doc.writeValue;
pub const valueOf = doc.valueOf;
pub const vec = doc.vec;

pub const Mark = time.Mark;
pub const round = time.round;
pub const tempo = time.tempo;
pub const secOf = time.secOf;
pub const tickOf = time.tickOf;
pub const snap = time.snap;
pub const gridOf = time.gridOf;
pub const DIVISORS = time.DIVISORS;

pub const Key = ops.Key;
pub const Op = ops.Op;
pub const Change = ops.Change;
pub const Dirty = ops.Dirty;
pub const apply = ops.apply;
pub const readOps = ops.readOps;
pub const writeOp = ops.writeOp;
pub const writeOps = ops.writeOps;
pub const Session = session.Session;

pub const HOLD_MIN = edit.HOLD_MIN;
pub const Clip = edit.Clip;
pub const readClip = edit.readClip;
pub const writeClip = edit.writeClip;

pub const Cache = baking.Cache;
pub const bake = baking.bake;
pub const forget = baking.forget;
pub const baseBpm = baking.baseBpm;
pub const officialClock = baking.officialClock;

pub const Issue = checks.Issue;
pub const verify = checks.verify;
pub const import = imports.import;

pub const VERSION = link.VERSION;
pub const Have = link.Have;
pub const Outcome = link.Outcome;
pub const outcome = link.outcome;
pub const snapshot = link.snapshot;
pub const cut = link.cut;
pub const Pending = link.Pending;
pub const Transport = link.Transport;
pub const target = link.target;
pub const off = link.off;

test {
    _ = doc;
    _ = time;
    _ = ops;
    _ = session;
    _ = edit;
    _ = baking;
    _ = checks;
    _ = imports;
    _ = rpe;
    _ = link;
}
