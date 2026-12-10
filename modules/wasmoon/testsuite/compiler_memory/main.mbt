///|
async fn main {
  let args = @env.args()
  guard args.length() == 3 else { abort("expected input.wasm output.artifact") }
  let bytes = @fs.read_binary(args[1])
  let started = @perf.tick_now()
  let artifact = @wasmoon_jit.compile_module(bytes)
  let elapsed = @perf.elapsed_us(started)
  let encoded = @artifact.encode(artifact)
  @fs.write_binary(args[2], encoded)
  println(elapsed)
}
