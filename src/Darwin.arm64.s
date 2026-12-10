// ============================================================================
//  Platform — macOS on Apple Silicon.
//  libSystem provides _main's caller and every kernel call (_read, _socket,
//  _localtime_r, ...), so all that is left to define is who we are, plus
//  the odd wrapper where the libc shape differs from ours.
//
//  The database file layer (contract shared with framework/Platform/Linux.*.s):
//
//    fd    _platform_open3(path, flags, mode)          O_* flags from os.inc
//    n     _platform_sys_pread(fd, buf, len, off)      one call: may be short
//    n     _platform_sys_pwrite(fd, buf, len, off)     one call: may be short
//    0     _platform_sys_fsync(fd)
//    0     _platform_sys_ftruncate(fd, len)
//    size  _platform_fstat_size(fd)
//    0     _platform_sys_unlink(path)
//    0     _platform_sys_getcwd(buf, size)             D5: getcwd(3)
//    0     _platform_fcntl_lock(fd, type, start, len)  F_SETLK, SEEK_SET; busy = -EAGAIN
//    us    _platform_now_us()                          UTC microseconds (gettimeofday)
//
//  The memory manager's (Support/Chunks), libSystem's mmap/munmap/madvise:
//
//    addr  _platform_sys_mmap(addr, len, prot, flags)  anonymous (fd -1, offset 0);
//                                             -errno on failure
//    0     _platform_sys_munmap(addr, len)
//    0     _platform_sys_madvise(addr, len, advice)    MADV_RELEASE (= MADV_FREE)
//
//  The thread runtime's (Foundation/Threads, phase T; same contract as Linux):
//
//    0     _platform_thread_start(ctx, entry)          pthread_create on the region's
//                                             stack (pthread_attr_setstack);
//                                             pthread_t kept in TC_PTHREAD
//    1     _platform_thread_gone(ctx)                  pthread_join (called once the
//                                             worker said TS_EXITING)
//    0     _platform_sys_mprotect(addr, len, prot)
//    0     _platform_sys_shutdown(fd, how)
//    n     _platform_poll_in(fd, timeout_ms)
//    0     _platform_sig_install(sig, handler)         sigaction, no SA_RESTART
//    0     _platform_sig_block(unblock)                pthread_sigmask, SIGINT+SIGTERM
//    0     _platform_set_nonblock(fd, on)
//
//  and the synchronisation and file identity Core and Sqlite need (P1-0e;
//  before, Core/Sync and Sqlite/Os called libSystem themselves):
//
//    void  _platform_mutex_lock(m*)                 m: 8 bytes, zero = unlocked;
//    void  _platform_mutex_unlock(m*)               not recursive (os_unfair_lock)
//    void  _platform_spin_pause()                   yield once; preserves every
//                                             register but x30, and the flags
//    void  _platform_sleep_us(us)
//    n     _platform_cpu_count()                    online CPUs; 4 when unknown
//    (dev, ino) _platform_file_id(fd)               x0:x1; (0, 0) when fstat fails
//
//  _main: TPIDR_EL0 is libSystem's, so a thread finds its context at the base
//  of its stack region (thread.inc, TCTX). _main maps a TSTACK_REGION-aligned
//  region for the main thread, moves sp onto it and calls _foundation_kernel_main.
//
//  Unlike libSystem (-1 + errno) these return -errno, like raw Linux
//  syscalls, so callers are the same on every target. The plain names
//  (_pread, _unlink, ...) are libSystem's own, hence the _sys_ prefix.
//  open() and fcntl() are variadic: on Apple arm64 the variadic argument
//  goes on the stack, not in a register.
// ============================================================================
.include "os.inc"
.include "arch.inc"
.include "platform/thread.inc"

SECTION_CSTRING
.globl _platform_arch, _platform_os, _platform_format
_platform_arch:   .asciz "arm64"
_platform_os:     .asciz "macOS"
_platform_format: .asciz "Mach-O"

// long _platform_random_bytes(buf, len) — arc4random_buf never fails; always 0
FN _platform_random_bytes
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl _arc4random_buf
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// Tail of every wrapper: x0 is libSystem's result (-1 on failure). Turn a
// failure into -errno, then pop the 16-byte frame record and return.
// \int = 1 when the result is a C int (sign-extend it first).
.macro ERRNO_RET int
.if \int
    sxtw x0, w0
.endif
    cmn x0, #1
    b.ne 1f
    bl ___error
    ldrsw x0, [x0]
    neg x0, x0
1:  ldp x29, x30, [sp], #16
    ret
.endm

.macro WRAP name, fn, int
FN \name
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl \fn
    ERRNO_RET \int
.endm

WRAP _platform_sys_pread,     _pread,     0
WRAP _platform_sys_pwrite,    _pwrite,    0
WRAP _platform_sys_fsync,     _fsync,     1
WRAP _platform_sys_ftruncate, _ftruncate, 1
WRAP _platform_sys_unlink,    _unlink,    1

// int _platform_sys_getcwd(buf, size) — D5: getcwd(3) returns buf or NULL; 0 or -errno
FN _platform_sys_getcwd
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl _getcwd
    cbz x0, 1f
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
1:  bl ___error
    ldrsw x0, [x0]
    neg x0, x0
    ldp x29, x30, [sp], #16
    ret

WRAP _platform_sys_munmap,    _munmap,    1
WRAP _platform_sys_madvise,   _madvise,   1

// addr _platform_sys_mmap(addr, len, prot, flags) — mmap(addr, len, prot, flags, -1, 0);
// MAP_FAILED (-1) becomes -errno
FN _platform_sys_mmap
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x4, #-1
    mov x5, #0
    bl _mmap
    ERRNO_RET 0

// noreturn _platform_sys_exit(code) — _exit(2): no atexit handlers, no stdio flush
FN _platform_sys_exit
    b __exit

// int _platform_open3(path, flags, mode) — open(path, flags, ...): mode on the stack
FN _platform_open3
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #16
    str x2, [sp]
    bl _open
    add sp, sp, #16
    ERRNO_RET 1

// long _platform_fstat_size(fd) — st_size, or -errno. struct stat (64-bit inodes)
// is 144 bytes with st_size at 96.
FN _platform_fstat_size
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #144
    mov x1, sp
    bl _fstat
    cbnz w0, 1f
    ldr x0, [sp, #96]
    add sp, sp, #144
    ldp x29, x30, [sp], #16
    ret
1:  add sp, sp, #144
    ERRNO_RET 1

// int _platform_fcntl_lock(fd, type, start, len) — fcntl(fd, F_SETLK, &flock).
// Darwin's struct flock: l_start 0, l_len 8, l_pid (int) 16,
// l_type (short) 20, l_whence (short) 22; 24 bytes.
FN _platform_fcntl_lock
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #48
    stp x2, x3, [sp, #16]           // l_start, l_len
    str wzr, [sp, #32]              // l_pid
    strh w1, [sp, #36]              // l_type
    strh wzr, [sp, #38]             // l_whence = SEEK_SET
    add x9, sp, #16
    str x9, [sp]                    // variadic arg: &flock
    mov x1, #F_SETLK
    bl _fcntl
    add sp, sp, #48
    ERRNO_RET 1

// uint64 _platform_now_us() — gettimeofday in microseconds (UTC)
FN _platform_now_us
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #16
    mov x0, sp
    mov x1, #0
    bl _gettimeofday
    ldr x9, [sp]                    // tv_sec
    ldrsw x10, [sp, #8]             // tv_usec (int)
    mov x11, #0x4240
    movk x11, #0xf, lsl #16         // 1,000,000
    madd x0, x9, x11, x10
    add sp, sp, #16
    ldp x29, x30, [sp], #16
    ret

// ---------------------------------------------------------------------------
//  Process entry: the main thread's context + stack region, then the app
// ---------------------------------------------------------------------------
FN _main
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #0
    mov x1, #(2 * TSTACK_REGION)
    mov x2, #(PROT_READ | PROT_WRITE)
    mov x3, #(MAP_PRIVATE | MAP_ANON)
    bl _platform_sys_mmap
    tbnz x0, #63, 8f
    mov x21, x0
    add x22, x0, #(TSTACK_REGION - 1) & 0xfff
    add x22, x22, #((TSTACK_REGION - 1) >> 12), lsl #12
    and x22, x22, #~(TSTACK_REGION - 1)
    subs x1, x22, x21               // trim the head
    b.eq 1f
    mov x0, x21
    bl _platform_sys_munmap
1:  add x0, x22, #(TSTACK_REGION >> 12), lsl #12
    mov x9, #(2 * TSTACK_REGION)
    add x9, x21, x9
    subs x1, x9, x0                 // trim the tail
    b.eq 2f
    bl _platform_sys_munmap
2:  str x22, [x22, #TC_SELF]
    str x22, [x22, #TC_REGION]
    mov x9, #TSTACK_REGION
    str x9, [x22, #TC_RSIZE]
    add x0, x22, #(TC_PAGES >> 12), lsl #12
    mov x1, #TSTACK_GUARD
    mov x2, #0                      // PROT_NONE
    bl _platform_sys_mprotect
    mov x9, sp
    add x10, x22, #(TSTACK_REGION >> 12), lsl #12
    mov sp, x10
    stp x9, xzr, [sp, #-16]!        // the libSystem stack, to return to
    mov x0, x19
    mov x1, x20
    bl _foundation_kernel_main
    ldp x9, xzr, [sp], #16
    mov sp, x9
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x29, x30, [sp], #48
    ret
8:  mov x0, #70                     // no memory for the main thread's region
    bl __exit

// ---------------------------------------------------------------------------
//  Threads (phase T)
// ---------------------------------------------------------------------------
// 0 _platform_thread_start(ctx, entry)
FN _platform_thread_start
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32                 // pthread_attr_t (64 bytes)
    bl _pthread_attr_init
    add x0, sp, #32
    ldr x1, [x19, #TC_REGION]
    add x1, x1, #((TC_PAGES + TSTACK_GUARD) >> 12), lsl #12
    ldr x2, [x19, #TC_RSIZE]
    sub x2, x2, #((TC_PAGES + TSTACK_GUARD) >> 12), lsl #12
    bl _pthread_attr_setstack
    add x0, x19, #TC_PTHREAD
    add x1, sp, #32
    mov x2, x20
    mov x3, x19
    bl _pthread_create
    mov x20, x0
    add x0, sp, #32
    bl _pthread_attr_destroy
    neg x0, x20                     // pthread_create returns the error number
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// 1 _platform_thread_gone(ctx) — joins (the worker has finished its work)
FN _platform_thread_gone
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x0, [x0, #TC_PTHREAD]
    mov x1, #0
    bl _pthread_join
    mov x0, #1
    ldp x29, x30, [sp], #16
    ret

WRAP _platform_sys_mprotect,  _mprotect,  1
WRAP _platform_sys_shutdown,  _shutdown,  1

// n _platform_poll_in(fd, timeout_ms)
FN _platform_poll_in
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str w0, [sp, #16]               // struct pollfd { int fd; short events, revents }
    mov w9, #1                      // POLLIN
    str w9, [sp, #20]
    mov x2, x1
    add x0, sp, #16
    mov x1, #1
    bl _poll
    sxtw x0, w0
    ldp x29, x30, [sp], #32
    ret

// _platform_sig_install(sig, handler) — struct sigaction { handler, mask u32, flags int }
FN _platform_sig_install
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x1, xzr, [sp, #16]
    add x1, sp, #16
    mov x2, #0
    bl _sigaction
    ldp x29, x30, [sp], #32
    ret

// _platform_sig_block(unblock) — SIG_BLOCK 1 / SIG_UNBLOCK 2
FN _platform_sig_block
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov w9, #0x4002                 // sigset_t: SIGINT, SIGTERM
    str w9, [sp, #16]
    add x0, x0, #1
    add x1, sp, #16
    mov x2, #0
    bl _pthread_sigmask
    ldp x29, x30, [sp], #32
    ret

// _platform_set_nonblock(fd, on) — fcntl is variadic: its third argument on the stack
FN _platform_set_nonblock
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #3                      // F_GETFL
    bl _fcntl
    tbnz w0, #31, 9f
    orr w9, w0, #4                  // O_NONBLOCK
    bic w10, w0, #4
    cmp x20, #0
    csel w9, w9, w10, ne
    sub sp, sp, #16
    str x9, [sp]
    mov x0, x19
    mov x1, #4                      // F_SETFL
    bl _fcntl
    add sp, sp, #16
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---------------------------------------------------------------------------
//  Synchronisation (Core's _core_mutex_* etc. branch here): os_unfair_lock
//  (a u32, 0 = unlocked) from libSystem.
// ---------------------------------------------------------------------------
FN _platform_mutex_lock
    b _os_unfair_lock_lock

FN _platform_mutex_unlock
    b _os_unfair_lock_unlock

// _platform_spin_pause — sched_yield; every register but x30 and the flags survive
FN _platform_spin_pause
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    stp x4, x5, [sp, #48]
    stp x6, x7, [sp, #64]
    stp x8, x9, [sp, #80]
    stp x10, x11, [sp, #96]
    stp x12, x13, [sp, #112]
    stp x14, x15, [sp, #128]
    stp x16, x17, [sp, #144]
    mrs x9, nzcv
    str x9, [sp, #160]
    bl _sched_yield
    ldr x9, [sp, #160]
    msr nzcv, x9
    ldp x0, x1, [sp, #16]
    ldp x2, x3, [sp, #32]
    ldp x4, x5, [sp, #48]
    ldp x6, x7, [sp, #64]
    ldp x8, x9, [sp, #80]
    ldp x10, x11, [sp, #96]
    ldp x12, x13, [sp, #112]
    ldp x14, x15, [sp, #128]
    ldp x16, x17, [sp, #144]
    ldp x29, x30, [sp], #176
    ret

// void _platform_sleep_us(us) — nanosleep (restarted after a signal only by the caller)
FN _platform_sleep_us
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x9, #0x4240
    movk x9, #0xf, lsl #16          // 1,000,000
    udiv x10, x0, x9
    msub x11, x10, x9, x0
    mov x9, #1000
    mul x11, x11, x9
    stp x10, x11, [sp, #16]         // struct timespec
    add x0, sp, #16
    mov x1, #0
    bl _nanosleep
    ldp x29, x30, [sp], #32
    ret

// n _platform_cpu_count() — sysctlbyname("hw.ncpu")
FN _platform_cpu_count
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str wzr, [sp, #16]
    mov x9, #4
    str x9, [sp, #24]               // size_t len
    LSTR x0, "hw.ncpu"
    add x1, sp, #16
    add x2, sp, #24
    mov x3, #0
    mov x4, #0
    bl _sysctlbyname
    ldrsw x9, [sp, #16]
    cmp w0, #0
    mov x10, #4
    csel x0, x9, x10, eq
    cmp x0, #1
    csel x0, x0, x10, ge
    ldp x29, x30, [sp], #32
    ret

// (dev, ino) _platform_file_id(fd) — (0, 0) when fstat fails. struct stat
// (64-bit inodes): st_dev i32 @0, st_ino u64 @8.
FN _platform_file_id
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #144
    mov x1, sp
    bl _fstat
    cbnz w0, 8f
    ldrsw x0, [sp]
    ldr x1, [sp, #8]
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  add sp, sp, #144
    ldp x29, x30, [sp], #16
    ret
