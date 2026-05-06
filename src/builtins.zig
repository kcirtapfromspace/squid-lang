const std = @import("std");
const effect_check = @import("effect_check.zig");

pub const BuiltinTypeRef = union(enum) {
    i64_,
    u64_,
    f64_,
    bool_,
    str_,
    ptr_,
    allocator_,
    unit_,
    stdlib_enum: StdlibEnumRef,
    vec_t: VecTypeRef,
    hashmap_kv: HashMapTypeRef,
    fn_: FnTypeRef,
    type_param: u32,
};

pub const StdlibEnumRef = struct {
    name: []const u8,
    args: []const BuiltinTypeRef,
};

pub const VecTypeRef = struct {
    elem: *const BuiltinTypeRef,
};

pub const HashMapTypeRef = struct {
    key: *const BuiltinTypeRef,
    value: *const BuiltinTypeRef,
};

pub const FnTypeRef = struct {
    params: []const BuiltinTypeRef,
    return_type: *const BuiltinTypeRef,
    effects: effect_check.EffectSet,
    effect_polymorphic: bool = false,
};

pub const TypeParamConstraint = enum {
    unconstrained,
    fn_typed,
};

pub const Builtin = struct {
    name: []const u8,
    type_params: []const []const u8,
    type_param_constraints: []const TypeParamConstraint = &.{},
    params: []const BuiltinTypeRef,
    return_type: BuiltinTypeRef,
    effects: effect_check.EffectSet,
};

const t_ref: BuiltinTypeRef = .{ .type_param = 0 };
const f_ref: BuiltinTypeRef = .{ .type_param = 0 };
const k_ref: BuiltinTypeRef = .{ .type_param = 0 };
const v_ref: BuiltinTypeRef = .{ .type_param = 1 };
const ptr_ref: BuiltinTypeRef = .ptr_;
const str_ref: BuiltinTypeRef = .str_;
const vec_t_ref: BuiltinTypeRef = .{ .vec_t = .{ .elem = &t_ref } };
const vec_str_ref: BuiltinTypeRef = .{ .vec_t = .{ .elem = &str_ref } };
const hashmap_kv_ref: BuiltinTypeRef = .{ .hashmap_kv = .{ .key = &k_ref, .value = &v_ref } };
const option_t_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "Option",
        .args = &.{t_ref},
    },
};
const option_v_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "Option",
        .args = &.{v_ref},
    },
};
const option_i64_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "Option",
        .args = &.{.i64_},
    },
};
const numerror_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "NumError",
        .args = &.{},
    },
};
const result_i64_numerror_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "Result",
        .args = &.{ .i64_, numerror_ref },
    },
};
const result_f64_numerror_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "Result",
        .args = &.{ .f64_, numerror_ref },
    },
};
const result_unit_fserror_ref: BuiltinTypeRef = .{
    .stdlib_enum = .{
        .name = "Result",
        .args = &.{ .unit_, .{ .stdlib_enum = .{ .name = "FsError", .args = &.{} } } },
    },
};

pub const all = [_]Builtin{
    .{ .name = "c_allocator", .type_params = &.{}, .params = &.{}, .return_type = .allocator_, .effects = .empty },
    .{ .name = "null_ptr", .type_params = &.{}, .params = &.{}, .return_type = .ptr_, .effects = .empty },
    .{ .name = "ptr_eq", .type_params = &.{}, .params = &.{ ptr_ref, ptr_ref }, .return_type = .bool_, .effects = .empty },
    .{ .name = "ptr_is_null", .type_params = &.{}, .params = &.{ptr_ref}, .return_type = .bool_, .effects = .empty },
    .{ .name = "int_to_str", .type_params = &.{}, .params = &.{ .allocator_, .i64_ }, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "print", .type_params = &.{}, .params = &.{.str_}, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.io) },
    .{
        .name = "read_file",
        .type_params = &.{},
        .params = &.{ .allocator_, .str_ },
        .return_type = .{ .stdlib_enum = .{
            .name = "Result",
            .args = &.{
                .str_,
                .{ .stdlib_enum = .{ .name = "FsError", .args = &.{} } },
            },
        } },
        .effects = effect_check.EffectSet.initMany(&.{ .fs, .alloc }),
    },
    .{ .name = "now", .type_params = &.{}, .params = &.{}, .return_type = .i64_, .effects = effect_check.EffectSet.initOne(.time) },
    .{ .name = "str_at", .type_params = &.{}, .params = &.{ .str_, .i64_ }, .return_type = .i64_, .effects = .empty },
    .{ .name = "str_concat", .type_params = &.{}, .params = &.{ .allocator_, .str_, .str_ }, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_free", .type_params = &.{}, .params = &.{ .allocator_, .str_ }, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_len", .type_params = &.{}, .params = &.{.str_}, .return_type = .i64_, .effects = .empty },
    .{ .name = "str_slice", .type_params = &.{}, .params = &.{ .allocator_, .str_, .i64_, .i64_ }, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "vec_new", .type_params = &.{"T"}, .params = &.{.allocator_}, .return_type = vec_t_ref, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "vec_push", .type_params = &.{"T"}, .params = &.{ vec_t_ref, t_ref }, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "vec_get", .type_params = &.{"T"}, .params = &.{ vec_t_ref, .i64_ }, .return_type = option_t_ref, .effects = .empty },
    .{ .name = "vec_len", .type_params = &.{"T"}, .params = &.{vec_t_ref}, .return_type = .i64_, .effects = .empty },
    .{ .name = "vec_free", .type_params = &.{"T"}, .params = &.{vec_t_ref}, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "hashmap_new", .type_params = &.{ "K", "V" }, .params = &.{.allocator_}, .return_type = hashmap_kv_ref, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "hashmap_insert", .type_params = &.{ "K", "V" }, .params = &.{ hashmap_kv_ref, k_ref, v_ref }, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "hashmap_get", .type_params = &.{ "K", "V" }, .params = &.{ hashmap_kv_ref, k_ref }, .return_type = option_v_ref, .effects = .empty },
    .{ .name = "hashmap_len", .type_params = &.{ "K", "V" }, .params = &.{hashmap_kv_ref}, .return_type = .i64_, .effects = .empty },
    .{ .name = "hashmap_free", .type_params = &.{ "K", "V" }, .params = &.{hashmap_kv_ref}, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_ends_with", .type_params = &.{}, .params = &.{ .str_, .str_ }, .return_type = .bool_, .effects = .empty },
    .{ .name = "str_index_of", .type_params = &.{}, .params = &.{ .str_, .str_ }, .return_type = option_i64_ref, .effects = .empty },
    .{ .name = "str_split", .type_params = &.{}, .params = &.{ .allocator_, .str_, .str_ }, .return_type = vec_str_ref, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_starts_with", .type_params = &.{}, .params = &.{ .str_, .str_ }, .return_type = .bool_, .effects = .empty },
    .{ .name = "str_to_int", .type_params = &.{}, .params = &.{.str_}, .return_type = result_i64_numerror_ref, .effects = .empty },
    .{ .name = "spawn_process", .type_params = &.{}, .params = &.{ .allocator_, vec_str_ref }, .return_type = .i64_, .effects = effect_check.EffectSet.initMany(&.{ .proc, .alloc }) },
    .{ .name = "write_file", .type_params = &.{}, .params = &.{ .allocator_, .str_, .str_ }, .return_type = result_unit_fserror_ref, .effects = effect_check.EffectSet.initMany(&.{ .fs, .alloc }) },
    .{ .name = "closure_free", .type_params = &.{"F"}, .type_param_constraints = &.{.fn_typed}, .params = &.{ .allocator_, f_ref }, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_codepoint_at", .type_params = &.{}, .params = &.{ .str_, .i64_ }, .return_type = option_i64_ref, .effects = .empty },
    .{ .name = "str_codepoint_byte_count", .type_params = &.{}, .params = &.{ .str_, .i64_ }, .return_type = .i64_, .effects = .empty },
    .{ .name = "str_is_valid_utf8", .type_params = &.{}, .params = &.{.str_}, .return_type = .bool_, .effects = .empty },
    .{ .name = "str_codepoint_count", .type_params = &.{}, .params = &.{.str_}, .return_type = .i64_, .effects = .empty },
    .{ .name = "u64_to_i64", .type_params = &.{}, .params = &.{.u64_}, .return_type = .i64_, .effects = .empty },
    .{ .name = "i64_to_u64", .type_params = &.{}, .params = &.{.i64_}, .return_type = .u64_, .effects = .empty },
    .{ .name = "int_to_float", .type_params = &.{}, .params = &.{.i64_}, .return_type = .f64_, .effects = .empty },
    .{ .name = "float_to_int", .type_params = &.{}, .params = &.{.f64_}, .return_type = result_i64_numerror_ref, .effects = .empty },
    .{ .name = "str_to_float", .type_params = &.{}, .params = &.{.str_}, .return_type = result_f64_numerror_ref, .effects = .empty },
    .{ .name = "f64_inf", .type_params = &.{}, .params = &.{}, .return_type = .f64_, .effects = .empty },
    .{ .name = "f64_neg_inf", .type_params = &.{}, .params = &.{}, .return_type = .f64_, .effects = .empty },
    .{ .name = "f64_nan", .type_params = &.{}, .params = &.{}, .return_type = .f64_, .effects = .empty },
};

pub const BuiltinDocNote = struct {
    name: []const u8,
    note: []const u8,
};

pub const doc_notes = [_]BuiltinDocNote{
    .{ .name = "c_allocator", .note = "returns the single v0 C/libc allocator handle" },
    .{ .name = "null_ptr", .note = "returns the opaque null pointer" },
    .{ .name = "ptr_eq", .note = "compares opaque pointer identity" },
    .{ .name = "ptr_is_null", .note = "true when the pointer is null" },
    .{ .name = "int_to_str", .note = "allocates decimal bytes for an i64" },
    .{ .name = "print", .note = "writes bytes and a trailing newline to stdout" },
    .{ .name = "read_file", .note = "reads a file into allocator-owned bytes or returns FsError" },
    .{ .name = "now", .note = "returns monotonic nanoseconds" },
    .{ .name = "str_at", .note = "returns byte at index and traps on out-of-bounds" },
    .{ .name = "str_concat", .note = "allocates concatenated bytes" },
    .{ .name = "str_free", .note = "frees allocator-owned strings" },
    .{ .name = "str_len", .note = "returns byte length" },
    .{ .name = "str_slice", .note = "allocates a half-open byte slice and traps on invalid bounds" },
    .{ .name = "vec_new", .note = "creates an empty vector handle" },
    .{ .name = "vec_push", .note = "appends to a vector handle" },
    .{ .name = "vec_get", .note = "returns Option.none when index is out of bounds" },
    .{ .name = "vec_len", .note = "returns current vector length" },
    .{ .name = "vec_free", .note = "frees the vector handle" },
    .{ .name = "hashmap_new", .note = "creates an empty hash map handle" },
    .{ .name = "hashmap_insert", .note = "inserts or overwrites a key/value pair" },
    .{ .name = "hashmap_get", .note = "returns Option.none when a key is absent" },
    .{ .name = "hashmap_len", .note = "returns current entry count" },
    .{ .name = "hashmap_free", .note = "frees the map handle" },
    .{ .name = "str_ends_with", .note = "byte suffix predicate" },
    .{ .name = "str_index_of", .note = "returns first byte index for a needle" },
    .{ .name = "str_split", .note = "allocates a Vec of borrowed byte slices and traps on empty separator" },
    .{ .name = "str_starts_with", .note = "byte prefix predicate" },
    .{ .name = "str_to_int", .note = "strict signed ASCII decimal parse" },
    .{ .name = "spawn_process", .note = "spawns argv with inherited stdio and returns shell-style exit code" },
    .{ .name = "write_file", .note = "truncates or creates a file and returns FsError on failure" },
    .{ .name = "closure_free", .note = "frees a captured closure environment" },
    .{ .name = "str_codepoint_at", .note = "decodes a UTF-8 scalar at a byte index" },
    .{ .name = "str_codepoint_byte_count", .note = "returns UTF-8 sequence width or zero" },
    .{ .name = "str_is_valid_utf8", .note = "validates the whole string as RFC 3629 UTF-8" },
    .{ .name = "str_codepoint_count", .note = "counts UTF-8 scalars or returns zero for invalid input" },
    .{ .name = "u64_to_i64", .note = "bit-reinterprets u64 as i64" },
    .{ .name = "i64_to_u64", .note = "bit-reinterprets i64 as u64" },
    .{ .name = "int_to_float", .note = "casts i64 to f64" },
    .{ .name = "float_to_int", .note = "truncates f64 to i64 or returns NumError" },
    .{ .name = "str_to_float", .note = "strict decimal/exponent float parse" },
    .{ .name = "f64_inf", .note = "returns positive infinity" },
    .{ .name = "f64_neg_inf", .note = "returns negative infinity" },
    .{ .name = "f64_nan", .note = "returns quiet NaN" },
};

pub fn docNote(name: []const u8) ?[]const u8 {
    for (doc_notes) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.note;
    }
    return null;
}

pub fn lookup(name: []const u8) ?Builtin {
    for (all) |builtin| {
        if (std.mem.eql(u8, builtin.name, name)) return builtin;
    }
    return null;
}

pub fn lookupIndex(name: []const u8) ?u32 {
    for (all, 0..) |builtin, i| {
        if (std.mem.eql(u8, builtin.name, name)) return @intCast(i);
    }
    return null;
}
