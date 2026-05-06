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
    .{ .name = "get", .type_params = &.{}, .params = &.{.str_}, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.net) },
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
