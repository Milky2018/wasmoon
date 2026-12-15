///|
/// Per-function compilation dumps captured for dump-on-trap.
pub struct JITFunctionDebug {
  ir : String
  target_vcode : String
  allocated_vcode : String
  machine_code : String
}

///|
pub fn JITFunctionDebug::JITFunctionDebug(
  ir : String,
  target_vcode : String,
  allocated_vcode : String,
  machine_code : String,
) -> JITFunctionDebug {
  { ir, target_vcode, allocated_vcode, machine_code, }
}

///|
/// Optional in-memory database of per-function debug dumps.
pub struct JITDebugDB {
  entries : Map[Int32, JITFunctionDebug]
}

///|
pub fn JITDebugDB::JITDebugDB() -> JITDebugDB {
  { entries: Map([]), }
}

///|
pub fn JITDebugDB::set(
  self : JITDebugDB,
  func_idx : Int32,
  debug : JITFunctionDebug,
) -> Unit {
  self.entries.set(func_idx, debug)
}

///|
pub fn JITDebugDB::get(
  self : JITDebugDB,
  func_idx : Int32,
) -> JITFunctionDebug? {
  self.entries.get(func_idx)
}
