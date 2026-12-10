//! fan for the site

/// whether the package has the file: 1 or 0
extern "env" fn coo_has(name_ptr: u32, name_len: u32) i32;
/// 1 once the wrapper wrote the file through coo_alloc and coo_give (then in coo_in, coo_in_len), 0 for none
extern "env" fn coo_file(name_ptr: u32, name_len: u32) i32;

/// chart file bytes and the package as json ({ pec, offset, info, extra }) -> slot 0 the .phc bytes,
/// slot 1 the names of the files its extras name as a json list
export fn coo_fan_convert(src_ptr: u32, src_len: u32, pkg_json_ptr: u32, pkg_json_len: u32) u32 {
    _ = .{ src_ptr, src_len, pkg_json_ptr, pkg_json_len, &coo_has, &coo_file };
    @panic("unported");
}
