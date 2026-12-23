///|
test "JIT signatures skip non-function imports and preserve shared function types" {
  let m = @wat.parse(
    (
      #|(module
      #|  (type (func (param i32) (result i32)))
      #|  (import "env" "memory" (memory 1))
      #|  (import "env" "a" (func (type 0)))
      #|  (import "env" "global" (global i32))
      #|  (import "env" "b" (func (param f64)))
      #|  (func (type 0) local.get 0))
    ),
  )
  let signatures = build_func_signatures(m)
  assert_eq(signatures[0].params, [I32])
  assert_eq(signatures[0].results, [I32])
  assert_eq(signatures[1].params, [F64])
  assert_true(signatures[1].results.is_empty())
  assert_eq(signatures[2], signatures[0])
}
