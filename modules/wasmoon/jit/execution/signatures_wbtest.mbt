///|
test "JIT signatures skip non-function imports and keep independent type arrays" {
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
  signatures[0].0.clear()
  signatures[0].1.clear()
  debug_inspect(signatures, content="[([], []), ([F64], []), ([I32], [I32])]")
}
