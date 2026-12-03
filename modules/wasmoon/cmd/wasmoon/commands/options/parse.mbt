///|
/// Split a NAME=VALUE argument at its first equals sign.
pub fn split_assignment(s : String) -> (String, String)? {
  guard s.split_once("=") is Some((name, value)) && !name.is_empty() else {
    return None
  }
  Some((name.to_owned(), value.to_owned()))
}

///|
/// Parse directory mapping in HOST_DIR or HOST_DIR::GUEST_DIR format
pub fn parse_dir_mapping(s : String) -> (String, String)? {
  guard !s.is_empty() else { return None }
  match s.split_once("::") {
    None => Some((s, s))
    Some((host, guest)) => {
      guard !host.is_empty() else { return None }
      let host = host.to_owned()
      Some((host, if guest.is_empty() { host } else { guest.to_owned() }))
    }
  }
}
