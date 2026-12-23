///|
/// File descriptor type
#derive(Eq, Debug)
pub(all) struct Fd(Int32)

///|
pub fn Fd::to_int(self : Fd) -> Int32 {
  self.0
}

///|
pub fn Fd::from_int(n : Int32) -> Fd {
  Fd(n)
}

///|
/// Clock identifiers
priv enum ClockId {
  /// Wall clock time
  Realtime // 0
  /// Monotonic clock
  Monotonic // 1
  /// CPU time of the current process
  ProcessCPUTimeId // 2
  /// CPU time of the current thread
  ThreadCPUTimeId // 3
}

///|
fn ClockId::from_i32(n : Int32) -> ClockId? {
  match n {
    0 => Some(Realtime)
    1 => Some(Monotonic)
    2 => Some(ProcessCPUTimeId)
    3 => Some(ThreadCPUTimeId)
    _ => None
  }
}

///|
/// WASI Rights - capability-based security flags
/// Reference: https://github.com/WebAssembly/WASI/blob/main/legacy/preview1/docs.md#-rights-flags
///
/// Each right represents a permission for file descriptor operations.
/// Rights are 64-bit flags, but only the lower 30 bits are valid (0-29).

///|
/// Right to invoke fd_datasync
let right_fd_datasync : Int64 = 1L << 0

///|
/// Right to invoke fd_read
let right_fd_read : Int64 = 1L << 1

///|
/// Right to invoke fd_seek
let right_fd_seek : Int64 = 1L << 2

///|
/// Right to invoke fd_fdstat_set_flags
let right_fd_fdstat_set_flags : Int64 = 1L << 3

///|
/// Right to invoke fd_sync
let right_fd_sync : Int64 = 1L << 4

///|
/// Right to invoke fd_tell
let right_fd_tell : Int64 = 1L << 5

///|
/// Right to invoke fd_write
let right_fd_write : Int64 = 1L << 6

///|
/// Right to invoke fd_advise
let right_fd_advise : Int64 = 1L << 7

///|
/// Right to invoke fd_allocate
let right_fd_allocate : Int64 = 1L << 8

///|
/// Right to invoke path_create_directory
let right_path_create_directory : Int64 = 1L << 9

///|
/// Right to invoke path_create_file
let right_path_create_file : Int64 = 1L << 10

///|
/// Right to invoke path_link (source)
let right_path_link_source : Int64 = 1L << 11

///|
/// Right to invoke path_link (target)
let right_path_link_target : Int64 = 1L << 12

///|
/// Right to invoke path_open
let right_path_open : Int64 = 1L << 13

///|
/// Right to invoke fd_readdir
let right_fd_readdir : Int64 = 1L << 14

///|
/// Right to invoke path_readlink
let right_path_readlink : Int64 = 1L << 15

///|
/// Right to invoke path_rename (source)
let right_path_rename_source : Int64 = 1L << 16

///|
/// Right to invoke path_rename (target)
let right_path_rename_target : Int64 = 1L << 17

///|
/// Right to invoke path_filestat_get
let right_path_filestat_get : Int64 = 1L << 18

///|
/// Right to invoke path_filestat_set_size
let right_path_filestat_set_size : Int64 = 1L << 19

///|
/// Right to invoke path_filestat_set_times
let right_path_filestat_set_times : Int64 = 1L << 20

///|
/// Right to invoke fd_filestat_get
let right_fd_filestat_get : Int64 = 1L << 21

///|
/// Right to invoke fd_filestat_set_size
let right_fd_filestat_set_size : Int64 = 1L << 22

///|
/// Right to invoke fd_filestat_set_times
let right_fd_filestat_set_times : Int64 = 1L << 23

///|
/// Right to invoke path_symlink
let right_path_symlink : Int64 = 1L << 24

///|
/// Right to invoke path_remove_directory
let right_path_remove_directory : Int64 = 1L << 25

///|
/// Right to invoke path_unlink_file
let right_path_unlink_file : Int64 = 1L << 26

///|
/// Right to invoke poll_oneoff
let right_poll_fd_readwrite : Int64 = 1L << 27

///|
/// Right to invoke sock_shutdown
let right_sock_shutdown : Int64 = 1L << 28

///|
/// Right to invoke sock_accept
let right_sock_accept : Int64 = 1L << 29

///|
/// Mask of all valid rights (bits 0-29)
let rights_all_valid : Int64 = (1L << 30) - 1L

///|
/// Check if a rights value contains only valid bits
fn is_valid_rights(rights : Int64) -> Bool {
  (rights & rights_all_valid.lnot()) == 0L
}
