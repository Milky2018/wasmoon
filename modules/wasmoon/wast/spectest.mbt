///|
pub fn create_spectest_module(
  store : @runtime.Store,
) -> @runtime.ModuleInstance raise @runtime.RuntimeError {
  @core_wast.create_spectest_module(store, print_char=c => @host_io.putchar(c))
}
