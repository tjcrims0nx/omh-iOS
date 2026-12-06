// Exercise the guest pidfd implementation with a one-entry process table.
#include <assert.h>
#include <stdlib.h>
#include "kernel/calls.h"
#include "kernel/task.h"
#include "kernel/fs.h"
#include "fs/fd.h"
#include "fs/poll.h"

lock_t pids_lock = LOCK_INITIALIZER;
static struct task child;
static struct tgroup group;
static struct fd *installed;
static unsigned wakes;

struct task *pid_get_task_zombie(dword_t pid) {
    return pid == child.pid ? &child : NULL;
}
struct task *pid_get_task(dword_t pid) {
    return child.zombie ? NULL : pid_get_task_zombie(pid);
}
struct fd *adhoc_fd_create(const struct fd_ops *ops) {
    struct fd *fd = calloc(1, sizeof(*fd));
    assert(fd);
    fd->ops = ops;
    list_init(&fd->pidfd_links);
    return fd;
}
fd_t f_install(struct fd *fd, int flags) {
    assert(flags == O_CLOEXEC_);
    installed = fd;
    return 3;
}
int fd_close(struct fd *fd) {
    fd->ops->close(fd);
    free(fd);
    return 0;
}
void poll_wakeup(struct fd *fd, int events) {
    assert(fd == installed && events == POLL_READ);
    wakes++;
}
int main(void) {
    child.pid = 17;
    child.group = &group;
    group.leader = &child;
    assert(sys_pidfd_open(child.pid, 0) == 3);
    assert(installed->ops->poll(installed) == 0);
    child.zombie = true;
    pidfd_notify_exit(child.pid);
    assert(wakes == 1 && installed->ops->poll(installed) == POLL_READ);
    fd_close(installed);

    // A child can exit before its parent gets to pidfd_open().
    assert(sys_pidfd_open(child.pid, 0) == 3);
    assert(installed->ops->poll(installed) == POLL_READ);
    fd_close(installed);
    assert(sys_pidfd_open(99, 0) == _ESRCH);
    return 0;
}
