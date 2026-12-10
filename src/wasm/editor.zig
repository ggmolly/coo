//! the editor for ts/editor.ts: documents and sessions are handles, ops, issues and clips cross as json text,
//! and the wrapper rebuilds its mirror of a document by replaying the change log after each call

/// fills len bytes at ptr with random ones, for the prefix of a session's ids
extern "env" fn coo_random(ptr: u32, len: u32) void;
