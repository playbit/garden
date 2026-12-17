// Disposable arm64 Linux init for the two QEMU test entries only.
typedef unsigned char byte;
#include "options.h"
typedef unsigned short u16;
typedef unsigned long  U;

static long call(long n, U a, U b, U c, U d, U e) {
    register U x8 asm("x8") = n;
    register U x0 asm("x0") = a;
    register U x1 asm("x1") = b;
    register U x2 asm("x2") = c;
    register U x3 asm("x3") = d;
    register U x4 asm("x4") = e;
    asm volatile("svc 0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x8) : "memory");
    return x0;
}
static void say(const char* s) {
    U n = 0;
    while (s[n])
        n++;
    call(64, 1, (U)s, n, 0, 0);
}
static void num(U i) {
    char hex[18];
    hex[16] = ' ';
    hex[17] = 0;
    for (int j = 15; j >= 0; j--, i >>= 4)
        hex[j] = "0123456789abcdef"[i & 15];
    say(hex);
}
static void end(void) {
    U wait[] = { 0, 400000000 };
    call(101, (U)wait, 0, 0, 0, 0);
    call(142, 0xfee1dead, 0x28121969, 0x4321fedc, 0, 0);
    for (;;)
        ;
}
static long ck(long r, const char* s) {
    if (r < 0) {
        say("FAIL ");
        say(s);
        num(r);
        say("\n");
        end();
    }
    return r;
}
static int op(const char* s, int flags) {
    return call(56, -100, (U)s, flags, 0600, 0);
}
static void closefd(int fd) {
    ck(call(57, fd, 0, 0, 0, 0), "close");
}
static long readfd(int fd, void* p, int n) {
    return call(63, fd, (U)p, n, 0, 0);
}
static void writefd(int fd, const void* p, int n) {
    long r = ck(call(64, fd, (U)p, n, 0, 0), "write");
    if (r != n)
        ck(-10, "short");
}
#define V(name) "/vars/Boot" name "-8be4df61-93ca-11d2-aa0d-00e098032b8c"
static byte buf[1024];
static int  get(const char* path) {
    int f = op(path, 0);
    if (f == -2)
        return -1;
    ck(f, path);
    int n = ck(readfd(f, buf, sizeof buf), "read");
    closefd(f);
    return n;
}
static int show(const char* name) {
    int n = get(name);
    say(name);
    say(" ");
    if (n == -1) {
        say("absent\n");
        return -1;
    }
    if (n < 6 || n % 2)
        ck(-1, "invalid variable");
    int first = buf[4] + 256 * buf[5];
    for (int i = 4; i + 1 < n && i < 14; i += 2)
        num(buf[i] + 256 * buf[i + 1]);
    say("\n");
    return first;
}
static void put(const char* name, const void* p, int n) {
    int f = ck(op(name, 65), name);
    say("SET ");
    say(name);
    say("\n");
    writefd(f, p, n);
    closefd(f);
    if (get(name) != n)
        ck(-1, "size");
    for (int i = 0; i < n; i++)
        if (buf[i] != ((byte*)p)[i])
            ck(-1, "verify");
    say("READBACK OK\n");
}

static void mountfs(const char* dev, const char* dir, const char* type) {
    ck(call(40, (U)dev, (U)dir, (U)type, 0, 0), type);
}
static void garden(void) {
    ck(call(39, (U) "/vars", 0, 0, 0, 0), "umount vars");
    ck(call(38, -100, (U) "/bedrock", -100, (U) "/init", 0), "rename");
    char *args[] = { "/init", 0 }, *env[] = { "store=/dev/vda2", POLICY 0 };
    call(221, (U)args[0], (U)args, (U)env, 0, 0);
    ck(-1, "exec");
}

// Scratch experiment. Writes only to an inactive, exact-size QEMU volume.
static byte chunk[65536], copy[65536], head[4096], invalid[4096];
static void transfer(int current, int next) {
    if (current != ENTRY || next != -1 || show(V("Order")) != ENTRY)
        ck(-1, "unexpected entry");
    mountfs("devtmpfs", "/dev", "devtmpfs");
    int src = ck(op("/dev/vdb", 0), "source");
    int dst = ck(op(ENTRY == 0x1a ? "/dev/vda3" : "/dev/vda1", 2), "inactive");
    for (int i = 0; i < 2; i++) {
        int f = i == 0 ? src : dst;
        if (call(62, f, 0, 2, 0, 0) != SIZE)
            ck(-1, "size");
        ck(call(62, f, 0, 0, 0, 0), "seek");
    }
    if (readfd(src, head, sizeof head) != sizeof head)
        ck(-1, "header");
    writefd(dst, invalid, sizeof invalid);
    ck(call(82, dst, 0, 0, 0, 0), "invalidate");
    for (U n = sizeof head; n < SIZE; n += sizeof chunk) {
        U size = SIZE - n < sizeof chunk ? SIZE - n : sizeof chunk;
        if (readfd(src, chunk, size) != (long)size)
            ck(-1, "read");
        writefd(dst, chunk, size);
    }
    ck(call(82, dst, 0, 0, 0, 0), "flush");
    ck(call(62, dst, 0, 0, 0, 0), "seek");
    writefd(dst, head, sizeof head);
    ck(call(82, dst, 0, 0, 0, 0), "publish");
    ck(call(62, src, 0, 0, 0, 0), "seek");
    ck(call(62, dst, 0, 0, 0, 0), "seek");
    for (U n = 0; n < SIZE; n += sizeof chunk) {
        if (readfd(src, chunk, sizeof chunk) != sizeof chunk
            || readfd(dst, copy, sizeof copy) != sizeof copy)
            ck(-1, "readback");
        for (U i = 0; i < sizeof chunk; i++)
            if (chunk[i] != copy[i])
                ck(-1, "compare");
    }
    closefd(src);
    closefd(dst);
    say("COPIED AND VERIFIED\n");
}

void _start(void) {
    int console = -1;
    for (int i = 0; i < 100 && console < 0; i++) {
        console = op("/dev/console", 2);
        if (console < 0) {
            U wait[] = { 0, 10000000 };
            call(101, (U)wait, 0, 0, 0, 0);
        }
    }
    ck(console, "console");
    for (int i = 0; i < 3; i++)
        if (console != i)
            ck(call(24, console, i, 0, 0, 0), "dup3");
    if (console > 2)
        closefd(console);
    say("PROBE " ID "\n");
    mountfs("none", "/vars", "efivarfs");
    int current = show(V("Current"));
    show(V("Order"));
    int next = show(V("Next"));
    say("ACTION?\n");
    char line[32] = { 0 };
    ck(readfd(0, line, 31), "input");
    u16 ab[] = { 7, 0, 0x1a, 0, 1, 2 }, ba[] = { 7, 0, 0x1b, 0x1a, 0, 1, 2 }, a[] = { 7, 0, 0x1a },
        b[] = { 7, 0, 0x1b };
    switch (line[0]) {
        case 'r': transfer(current, next); break;
        case 'i':
            put(V("001A"), optA, sizeof optA);
            put(V("001B"), optB, sizeof optB);
            put(V("Order"), ab, sizeof ab);
            break;
        case 'b': put(V("Next"), b, 6); break;
        case 'a': put(V("Next"), a, 6); break;
        case 'c':
            if (current != ENTRY || next != -1)
                ck(-1, "unexpected");
            put(V("Order"), current == 0x1b ? ba : ab, current == 0x1b ? sizeof ba : sizeof ab);
            break;
        case 'g': garden(); break;
        case 'x': break;
        default:  ck(-1, "action");
    }
    say("DONE\n");
    end();
}
