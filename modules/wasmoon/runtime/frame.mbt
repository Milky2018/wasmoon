///|
/// Call frame for function execution
#derive(Debug)
struct Frame {
  locals : Array[@types.Value]
}

///|
pub fn Frame::Frame(locals : Array[@types.Value]) -> Frame {
  { locals, }
}

///|
pub fn Frame::get_local(
  self : Frame,
  idx : Int32,
) -> @types.Value raise RuntimeError {
  if idx < 0 || idx >= self.locals.length() {
    raise TypeMismatch
  }
  self.locals[idx]
}

///|
pub fn Frame::set_local(
  self : Frame,
  idx : Int32,
  value : @types.Value,
) -> Unit raise RuntimeError {
  if idx < 0 || idx >= self.locals.length() {
    raise TypeMismatch
  }
  self.locals[idx] = value
}

///|
/// Snapshot local values (for GC root collection/debugging)
pub fn Frame::locals_values(self : Frame) -> Array[@types.Value] {
  [..self.locals]
}
