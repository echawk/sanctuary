/// libc / Darwin / Glibc: the C boundary that ships with the platform (decision 17 of
/// `docs/design.md`).
///
/// A dependency's Swift is analysed from source, but the system calls it ends in have no Swift source: `socket`,
/// `read`, `kevent`, `clock_gettime`, `arc4random`. They are modelled here, each with a reason. Every other C symbol
/// (a library such as BoringSSL, zlib or libvips) stays `.unknown` unless the project vouches for it with `assume:`.
extension Catalog {
    private static func group(_ symbols: [String], _ effects: [EffectName], _ reason: String)
        -> [Config.CatalogEntry]
    {
        symbols.map { Config.CatalogEntry(symbol: $0, effects: effects, reason: "libc: " + reason) }
    }

    /// The libc entries, keyed by the bare C function name. `Darwin.read` and `Glibc.read` match them too.
    public static let libcDocumented: [Config.CatalogEntry] =
        group(
            [
                "socket", "socketpair", "connect", "bind", "listen", "accept", "accept4", "getsockname",
                "getpeername", "getsockopt", "setsockopt", "send", "sendto", "sendmsg", "sendmmsg", "recv",
                "recvfrom", "recvmsg", "recvmmsg", "shutdown", "getaddrinfo", "getnameinfo", "gethostbyname",
                "getifaddrs", "if_nametoindex", "if_indextoname",
            ], ["net"], "a socket or name-resolution system call")
        + group(
            [
                "read", "write", "pread", "pwrite", "readv", "writev", "close", "dup", "dup2", "dup3", "pipe",
                "pipe2", "fcntl", "ioctl", "poll", "ppoll", "select", "pselect", "epoll_create",
                "epoll_create1", "epoll_ctl", "epoll_wait", "epoll_pwait", "eventfd", "eventfd_read",
                "eventfd_write", "timerfd_create", "timerfd_settime", "kqueue", "kevent", "kevent64",
                "sendfile", "splice", "copy_file_range", "fflush", "fsync", "fdatasync",
            ], ["io"],
            "a descriptor or readiness-polling system call: the descriptor may be a file, a socket or a pipe"
        )
        + group(
            [
                "open", "openat", "creat", "unlink", "unlinkat", "rename", "renameat", "mkdir", "mkdirat",
                "rmdir", "stat", "fstat", "lstat", "fstatat", "statx", "access", "faccessat", "chmod",
                "fchmod", "fchmodat", "chown", "fchown", "truncate", "ftruncate", "lseek", "readlink",
                "realpath", "opendir", "fdopendir", "readdir", "readdir_r", "closedir", "symlink", "link",
                "getcwd", "chdir", "fchdir", "mkstemp", "flock", "utimensat", "futimens", "getdents64",
                "statfs", "fstatfs", "statvfs", "fpathconf", "pathconf", "copyfile", "fcopyfile",
            ], ["fs"], "a file-system system call")
        + group(
            [
                "clock_gettime", "clock_gettime_nsec_np", "clock_getres", "gettimeofday", "time",
                "mach_absolute_time", "mach_continuous_time", "mach_timebase_info", "nanosleep",
                "clock_nanosleep", "clock", "localtime_r", "gmtime_r", "mktime", "timegm",
            ], ["clock"], "reads or waits on a clock")
        + group(
            [
                "arc4random", "arc4random_uniform", "arc4random_buf", "getrandom", "getentropy", "rand",
                "random", "srand", "srandom", "rand_r", "drand48", "erand48", "lrand48",
                "SecRandomCopyBytes",
            ], ["random"], "draws from the system random source")
        + group(
            [
                "sysconf", "getpid", "getppid", "getuid", "geteuid", "getgid", "getegid", "gettid",
                "getrlimit", "setrlimit", "getpagesize", "uname", "gethostname", "getrusage",
                "sched_getaffinity", "sched_getcpu", "signal", "sigaction", "sigprocmask", "pthread_sigmask",
                "sigaltstack", "raise", "kill", "abort", "_exit", "setenv", "unsetenv", "umask",
            ], ["env"], "reads or changes process state")
        + group(
            ["printf", "puts", "putchar", "fputs", "fprintf", "perror", "syslog"], ["log"],
            "writes text to stdout, stderr or the system log")
        + group(
            [
                "mmap", "munmap", "mprotect", "madvise", "mlock", "posix_memalign", "aligned_alloc", "calloc",
                "realloc", "memset", "memset_s", "memmove", "freeaddrinfo", "freeifaddrs",
            ], ["unsafe"], "raw memory management")
        + group(
            [
                "pthread_mutex_init", "pthread_mutex_destroy", "pthread_mutex_lock", "pthread_mutex_unlock",
                "pthread_mutex_trylock", "pthread_mutexattr_init", "pthread_mutexattr_destroy",
                "pthread_mutexattr_settype", "pthread_cond_init", "pthread_cond_destroy", "pthread_cond_wait",
                "pthread_cond_timedwait", "pthread_cond_signal", "pthread_cond_broadcast",
                "pthread_condattr_init", "pthread_condattr_destroy", "pthread_rwlock_init",
                "pthread_rwlock_destroy", "pthread_rwlock_rdlock", "pthread_rwlock_wrlock",
                "pthread_rwlock_unlock", "pthread_self", "pthread_equal", "pthread_key_create",
                "pthread_key_delete", "pthread_getspecific", "pthread_setspecific", "pthread_once",
                "pthread_create", "pthread_join", "pthread_detach", "pthread_setname_np",
                "pthread_threadid_np", "pthread_attr_init", "pthread_attr_destroy", "sched_yield",
                "os_unfair_lock_lock", "os_unfair_lock_unlock", "os_unfair_lock_trylock",
            ], [], "locking and thread bookkeeping are synchronisation, not an observable effect")
        + group(
            [
                "strlen", "strnlen", "strcmp", "strncmp", "memcmp", "memchr", "strchr", "strrchr", "strerror",
                "strerror_r", "strtol", "strtoul", "strtoll", "strtoull", "strtod", "atoi", "atol", "atof",
                "htons", "htonl", "ntohs", "ntohl", "inet_pton", "inet_ntop", "gai_strerror",
                "mach_task_self_",
                "CInt", "CUnsignedInt", "CLong", "CUnsignedLong", "CShort", "CUnsignedShort", "CChar",
                "CUnsignedChar", "CLongLong", "CUnsignedLongLong", "CFloat", "CDouble", "CBool", "size_t",
                "ssize_t", "socklen_t", "mode_t", "off_t", "pid_t", "Darwin.errno", "Glibc.errno",
                "dispatchPrecondition",
            ], [], "a pure function or conversion on values (errno is a thread-local read)")
        + dispatch

    /// Foundation's C functions on `Decimal` values.
    static let foundationDecimal: [Config.CatalogEntry] = [
        "NSDecimalRound", "NSDecimalAdd", "NSDecimalSubtract", "NSDecimalMultiply", "NSDecimalDivide",
        "NSDecimalCompare", "NSDecimalNormalize", "NSDecimalPower", "NSDecimalMultiplyByPowerOf10",
        "NSDecimalIsNotANumber", "NSDecimalCopy", "NSDecimalCompact",
    ].map {
        Config.CatalogEntry(
            symbol: $0, effects: [], reason: "Foundation: decimal arithmetic on values, no I/O")
    }

    /// Grand Central Dispatch classes, which the compiler imports under `__C`.
    private static let dispatch: [Config.CatalogEntry] = [
        "OS_dispatch_queue", "OS_dispatch_source", "OS_dispatch_group", "OS_dispatch_semaphore",
        "OS_dispatch_data", "OS_dispatch_io", "OS_dispatch_workloop",
    ].map {
        Config.CatalogEntry(
            symbol: "__C.\($0).*", effects: [],
            reason:
                "Dispatch: scheduling and synchronisation; the closures it runs count where they are written")
    }

    /// Data a C header declares: struct and union fields, enumerators and object-like macros. Reading one runs no
    /// code. The compiler-made initialisers of imported C structs (`__C.stat.init()`) are values too. Functions
    /// (`c:@F@`) are never in this set.
    static func isCValue(usr: String, qualified q: QualifiedName) -> Bool {
        if usr.hasPrefix("c:") {
            return usr.contains("@FI@") || usr.contains("@macro@") || usr.hasPrefix("c:@E@")
                || usr.hasPrefix("c:@Ea@")
        }
        return q.components.first == "__C" && q.member == "init"
    }
}
