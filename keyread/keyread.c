/* keyread - read one key press (or auto-repeat) from any /dev/input/event*.
 * Usage: keyread <timeout-seconds>
 * Prints the Linux key code on stdout and exits 0 on a press/repeat,
 * exits 1 on timeout or error.
 *
 * Bare-metal build (-nostdlib, raw EABI syscalls): no libc needed, so it
 * builds with arm-none-eabi-gcc. input_event is 16 bytes on 32-bit ARM.
 */
typedef unsigned int u32;
typedef unsigned short u16;

struct input_event {
    u32 sec;
    u32 usec;
    u16 type;
    u16 code;
    int value;
};

#define EV_KEY 0x01
#define MAX_DEVS 16

/* ARM EABI syscall numbers */
#define SYS_exit 1
#define SYS_read 3
#define SYS_write 4
#define SYS_open 5
#define SYS_nanosleep 162

static int sys1(int n, int a)
{
    register int r7 __asm__("r7") = n;
    register int r0 __asm__("r0") = a;
    __asm__ volatile("svc 0" : "+r"(r0) : "r"(r7) : "memory");
    return r0;
}

static int sys2(int n, int a, int b)
{
    register int r7 __asm__("r7") = n;
    register int r0 __asm__("r0") = a;
    register int r1 __asm__("r1") = b;
    __asm__ volatile("svc 0" : "+r"(r0) : "r"(r1), "r"(r7) : "memory");
    return r0;
}

static int sys3(int n, int a, int b, int c)
{
    register int r7 __asm__("r7") = n;
    register int r0 __asm__("r0") = a;
    register int r1 __asm__("r1") = b;
    register int r2 __asm__("r2") = c;
    __asm__ volatile("svc 0" : "+r"(r0) : "r"(r1), "r"(r2), "r"(r7) : "memory");
    return r0;
}

static void sys_exit(int code)
{
    sys1(SYS_exit, code);
    for (;;)
        ;
}

static int parse_uint(const char *s)
{
    int v = 0;
    while (*s >= '0' && *s <= '9') {
        v = v * 10 + (*s - '0');
        s++;
    }
    return v;
}

/* "/dev/input/event" + decimal(i) into buf, returns length */
static int make_path(char *buf, int i)
{
    const char *pfx = "/dev/input/event";
    int len = 0;
    while (pfx[len])
        buf[len] = pfx[len], len++;
    char tmp[12];
    int t = 0;
    if (i == 0)
        tmp[t++] = '0';
    while (i > 0) {
        tmp[t++] = '0' + (i % 10);
        i /= 10;
    }
    while (t > 0)
        buf[len++] = tmp[--t];
    buf[len] = 0;
    return len;
}

static void print_uint(int v)
{
    char buf[16];
    int len = 0;
    if (v == 0) {
        buf[len++] = '0';
    } else {
        char tmp[12];
        int t = 0;
        while (v > 0) {
            tmp[t++] = '0' + (v % 10);
            v /= 10;
        }
        while (t > 0)
            buf[len++] = tmp[--t];
    }
    buf[len++] = '\n';
    sys3(SYS_write, 1, (int)buf, len);
}

int main(int argc, char **argv)
{
    int timeout_s = 8;
    if (argc > 1)
        timeout_s = parse_uint(argv[1]);
    if (timeout_s < 0)
        timeout_s = 0;

    int fds[MAX_DEVS];
    int nfds = 0;
    char path[64];

    for (int i = 0; i < 32 && nfds < MAX_DEVS; i++) {
        make_path(path, i);
        int fd = sys2(SYS_open, (int)path, 04000 /* O_NONBLOCK */);
        if (fd >= 0)
            fds[nfds++] = fd;
    }

    /* 20 ms slices: at most timeout_s*50 polls */
    int slices = timeout_s * 50;
    for (int it = slices; ; it--) {
        for (int i = 0; i < nfds; i++) {
            struct input_event ev;
            int r;
            while ((r = sys3(SYS_read, fds[i], (int)&ev, sizeof(ev)))
                   == (int)sizeof(ev)) {
                if (ev.type == EV_KEY && ev.value != 0) {
                    print_uint(ev.code);
                    sys_exit(0);
                }
            }
        }
        if (it <= 0)
            break;
        /* nanosleep(0.02s) */
        unsigned int ts[2] = {0, 20000000};
        sys2(SYS_nanosleep, (int)ts, 0);
    }
    sys_exit(1);
    return 1;
}

__asm__(".global _start\n"
        "_start:\n"
        "\tldr r0, [sp]\n"
        "\tadd r1, sp, #4\n"
        "\tbl main\n"
        "\tmov r7, #1\n"
        "\tsvc 0\n");
