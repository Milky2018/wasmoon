///|
pub fn readonly_loop_wat(
  memory : String,
  before : String,
  in_loop : String,
  limit~ : String = "local.get $n",
) -> String {
  let wat =
    $|(module (memory \{memory})
    $| (func (export "run") (param $n i32) (result i32) (local $i i32) (local $sum i32)
    $|   i32.const 0 i32.load i32.const 4 i32.load i32.sub local.set $sum
    $|   \{before}
    $|   loop $again
    $|     local.get $i \{limit} i32.lt_s if
    $|       \{in_loop}
    $|       local.get $i i32.const 0 i32.load i32.const 1 i32.sub i32.le_s if else unreachable end
    $|       local.get $i i32.const 0 i32.ge_s if else unreachable end
    $|       local.get $i i32.const 4 i32.load i32.const 1 i32.sub i32.le_s if else unreachable end
    $|       local.get $i i32.const 0 i32.ge_s if else unreachable end
    $|       local.get $sum local.get $i i32.add local.set $sum
    $|       local.get $i i32.const 1 i32.add local.set $i br $again
    $|     end
    $|   end local.get $sum)
    $| (func (export "setup") (param $a i32) (param $b i32)
    $|   i32.const 0 local.get $a i32.store i32.const 4 local.get $b i32.store))
  wat
}
