const config_test_module = @import("config_test.zig");
const run_test_module = @import("run_test.zig");

test {
    _ = config_test_module;
    _ = run_test_module;
}
