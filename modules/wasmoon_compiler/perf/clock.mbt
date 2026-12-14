///|
struct Instant(Int64)

///|
#cfg(target="native")
extern "c" fn instant_now_ffi() -> Int64 = "wasmoon_jit_perf_instant_now_ffi"

///|
pub fn instant_now() -> Instant {
  Instant(instant_now_ffi())
}

///|
#cfg(target="native")
extern "c" fn instant_as_secs_f64_ffi(i : Int64) -> Double = "wasmoon_jit_perf_instant_as_secs_f64_ffi"

///|
pub fn instant_elapsed_as_secs_f64(i : Instant) -> Double {
  let now = instant_now()
  instant_as_secs_f64_ffi(now.0) - instant_as_secs_f64_ffi(i.0)
}

///|
#cfg(not(target="native"))
fn instant_now_ffi() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
#cfg(not(target="native"))
fn instant_as_secs_f64_ffi(i : Int64) -> Double {
  i.to_double() / 1000.0
}
