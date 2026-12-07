///|
pub const RIGHTS_FD_DATASYNC : Int64 = 0x1L

///|
pub const RIGHTS_FD_READ : Int64 = 0x2L

///|
pub const RIGHTS_FD_SEEK : Int64 = 0x4L

///|
pub const RIGHTS_FD_FDSTAT_SET_FLAGS : Int64 = 0x8L

///|
pub const RIGHTS_FD_SYNC : Int64 = 0x10L

///|
pub const RIGHTS_FD_TELL : Int64 = 0x20L

///|
pub const RIGHTS_FD_WRITE : Int64 = 0x40L

///|
pub const RIGHTS_FD_ADVISE : Int64 = 0x80L

///|
pub const RIGHTS_FD_ALLOCATE : Int64 = 0x100L

///|
pub const RIGHTS_PATH_CREATE_DIRECTORY : Int64 = 0x200L

///|
pub const RIGHTS_PATH_CREATE_FILE : Int64 = 0x400L

///|
pub const RIGHTS_PATH_LINK_SOURCE : Int64 = 0x800L

///|
pub const RIGHTS_PATH_LINK_TARGET : Int64 = 0x1000L

///|
pub const RIGHTS_PATH_OPEN : Int64 = 0x2000L

///|
pub const RIGHTS_FD_READDIR : Int64 = 0x4000L

///|
pub const RIGHTS_PATH_READLINK : Int64 = 0x8000L

///|
pub const RIGHTS_PATH_RENAME_SOURCE : Int64 = 0x10000L

///|
pub const RIGHTS_PATH_RENAME_TARGET : Int64 = 0x20000L

///|
pub const RIGHTS_PATH_FILESTAT_GET : Int64 = 0x40000L

///|
pub const RIGHTS_PATH_FILESTAT_SET_SIZE : Int64 = 0x80000L

///|
pub const RIGHTS_PATH_FILESTAT_SET_TIMES : Int64 = 0x100000L

///|
pub const RIGHTS_FD_FILESTAT_GET : Int64 = 0x200000L

///|
pub const RIGHTS_FD_FILESTAT_SET_SIZE : Int64 = 0x400000L

///|
pub const RIGHTS_FD_FILESTAT_SET_TIMES : Int64 = 0x800000L

///|
pub const RIGHTS_PATH_SYMLINK : Int64 = 0x1000000L

///|
pub const RIGHTS_PATH_REMOVE_DIRECTORY : Int64 = 0x2000000L

///|
pub const RIGHTS_PATH_UNLINK_FILE : Int64 = 0x4000000L

///|
pub const RIGHTS_POLL_FD_READWRITE : Int64 = 0x8000000L

///|
pub const ERRNO_ACCES : Int32 = 2

///|
pub const ERRNO_AGAIN : Int32 = 6

///|
pub const ERRNO_BADF : Int32 = 8

///|
pub const ERRNO_EXIST : Int32 = 20

///|
pub const ERRNO_INVAL : Int32 = 28

///|
pub const ERRNO_ISDIR : Int32 = 31

///|
pub const ERRNO_LOOP : Int32 = 32

///|
pub const ERRNO_NAMETOOLONG : Int32 = 37

///|
pub const ERRNO_NOENT : Int32 = 44

///|
pub const ERRNO_NOMEM : Int32 = 48

///|
pub const ERRNO_NOTDIR : Int32 = 54

///|
pub const ERRNO_NOTEMPTY : Int32 = 55

///|
pub const ERRNO_NOTSUP : Int32 = 58

///|
pub const ERRNO_PERM : Int32 = 63

///|
pub const ERRNO_NOTCAPABLE : Int32 = 76

///|
pub const OFLAGS_CREAT : Int32 = 1

///|
pub const OFLAGS_DIRECTORY : Int32 = 2

///|
pub const OFLAGS_EXCL : Int32 = 4

///|
pub const OFLAGS_TRUNC : Int32 = 8

///|
pub const FDFLAGS_APPEND : Int32 = 1

///|
pub const FDFLAGS_NONBLOCK : Int32 = 4

///|
pub const FDFLAGS_SYNC : Int32 = 16

///|
pub const FSTFLAGS_ATIM : Int32 = 1

///|
pub const FSTFLAGS_ATIM_NOW : Int32 = 2

///|
pub const FSTFLAGS_MTIM : Int32 = 4

///|
pub const FSTFLAGS_MTIM_NOW : Int32 = 8

///|
pub const LOOKUPFLAGS_SYMLINK_FOLLOW : Int32 = 1

///|
pub const FILETYPE_DIRECTORY : Int32 = 3

///|
pub const FILETYPE_REGULAR_FILE : Int32 = 4

///|
pub const FILETYPE_SYMBOLIC_LINK : Int32 = 7

///|
pub const WHENCE_SET : Int32 = 0

///|
pub const WHENCE_CUR : Int32 = 1

///|
pub const WHENCE_END : Int32 = 2

///|
pub const ADVICE_NORMAL : Int32 = 0

///|
pub const ADVICE_DONTNEED : Int32 = 4

///|
pub const FILETYPE_CHARACTER_DEVICE : Int32 = 2
