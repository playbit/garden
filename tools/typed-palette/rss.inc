/* Included inside vm_reap in the private image. Read the cell mm's
 * high-water mark before termination, excluding the pre-exec CLONE_VM. */
char path[32] = { 0 };
uint32_t pos = sizeof path - sizeof "/status";
memcpy(path + pos, "/status", sizeof "/status");
uint32_t pid = (uint32_t)vm->pid;
for (uint32_t i = 0; pid && i < 10; ++i) {
    path[--pos] = (char)('0' + pid % 10);
    pid /= 10;
}
pos -= 6;
memcpy(path + pos, "/proc/", 6);
int64_t fd = linux_openat(LINUX_AT_FDCWD, path + pos, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
if (fd < 0)
    bedrock_die("cannot open cell status");
char buf[2048];
int64_t size = linux_read(fd, buf, sizeof buf);
if (linux_close(fd) < 0 || size <= 0 || size > (int64_t)sizeof buf)
    bedrock_die("cannot read cell status");
uint32_t i = 0;
for (; i + 6 < (uint32_t)size; ++i) {
    if (!memcmp(buf + i, "VmHWM:", 6))
        break;
}
uint32_t end = i;
while (end < (uint32_t)size && buf[end] != '\n')
    ++end;
if (i + 6 >= end || end == (uint32_t)size)
    bedrock_die("missing cell VmHWM");
print_bytes(BEDROCK_STDERR, buf + i, end - i + 1);
