// Only the layout test needs files outside the compiler module at compile time.
// zig test --test-runner tests/fmt/runner.zig --test-filter layout --dep imports_in --dep imports_out --dep style_in --dep style_out -Mroot=compiler/format.zig -Mstyle_in=tests/fmt/style.in.sq -Mstyle_out=tests/fmt/style.out.sq -Mimports_in=tests/fmt/imports.in.sq -Mimports_out=tests/fmt/imports.out.sq
pub const embedded_fixtures = true;

pub fn main() !void {
    for (@import("builtin").test_functions) |t| try t.func();
}
