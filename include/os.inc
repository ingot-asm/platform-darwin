// ============================================================================
//  os.inc — macOS (Mach-O). Kernel calls go through libSystem, which macOS
//  requires instead of raw syscalls: read, write, open, socket, ...
// ============================================================================
.equ OS_DARWIN, 1
.equ OS_LINUX, 0

.macro SECTION_TEXT
    .text
.endm
// Read-only text and tables, as Linux's plain .rodata.str: NOT __cstring.
// A cstring_literals section is a pool the linker splits at every NUL,
// deduplicates and reorders, so a table in it (.ascii without a NUL, bytes with
// NULs inside, a label partway into a string: printf's `adigits` / `aprefix`)
// no longer sits where its label says. Seen on a Mac (2026-12-10: %#x printed
// digits after "0x"); lld keeps them in place, so only a Mac shows it.
.macro SECTION_CSTRING
    .section __TEXT,__const
.endm
.macro SECTION_DATA
    .section __DATA,__data
.endm
.macro SECTION_CONST
    .section __DATA,__const
.endm

// Registries (MODULES.md "Extension points"): one data section per registry,
// __DATA,__ig_<name> (section names are at most 16 characters), filled by any
// object file; the linker gives its bounds as section$start$/section$end$
// symbols (REG_BOUNDS in arch.inc). Entries are .quad records (registry.inc).
.macro REGISTRY_SECTION name
    .section __DATA,__ig_\name
    .p2align 3
.endm

// Zero-filled storage; does not change the current section.
.macro BSS name, size, align
    .zerofill __DATA,__bss,\name,\size,\align
.endm

// <sys/socket.h>
.equ SOL_SOCKET,   0xffff
.equ SO_REUSEADDR, 0x0004
.equ SO_RCVTIMEO,  0x1006
.equ SO_NOSIGPIPE, 0x1022
// struct sockaddr_in starts with sin_len (u8), then sin_family (u8)
.equ SOCKADDR_FAMILY_HALF, (2 << 8) | 16

// <sys/fcntl.h> — open(2) flags and POSIX record locks (values differ from Linux)
.equ O_RDONLY,    0
.equ O_WRONLY,    1
.equ O_RDWR,      2
.equ O_APPEND,    0x8
.equ O_CREAT,     0x200
.equ O_TRUNC,     0x400
.equ O_EXCL,      0x800
.equ O_CLOEXEC,   0x1000000
.equ F_SETLK,     8
.equ F_RDLCK,     1
.equ F_UNLCK,     2
.equ F_WRLCK,     3
.equ SEEK_SET,    0
// errno values the database layer tests for (-errno from the wrappers)
.equ ENOENT,      2
.equ EINTR,       4
.equ EIO,         5
.equ EBADF,       9
.equ EAGAIN,      35
.equ EACCES,      13
.equ EEXIST,      17
.equ ENOSPC,      28
// <sys/mman.h> — the memory manager (Support/Chunks)
.equ PROT_READ,     1
.equ PROT_WRITE,    2
.equ MAP_PRIVATE,   2
.equ MAP_ANON,      0x1000
.equ MAP_NORESERVE, 0x40        /* accepted and ignored by macOS */
.equ MADV_RELEASE,  5           /* MADV_FREE: reclaimable at once; Darwin's MADV_DONTNEED does nothing */
.equ ENOMEM,        12
