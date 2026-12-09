/* SPDX-License-Identifier: GPL-2.0-only */
/* Included by mm/shmem.c. A sealed cell owns no descriptor for its pages.
 * Its supervisor identifies the cell by pidfd and the pages by file offset. */
#include <linux/kthread.h>
#include <linux/mman.h>
#include <linux/pid.h>
#include <linux/ptrace.h>
#include <linux/sched/mm.h>
#include <linux/sched/task.h>
#include <linux/seccomp.h>
#include <linux/workqueue.h>
#include "task-map.h"

struct garden_map_job {
	unsigned int op;
	struct work_struct work;
	struct mm_struct *mm;
	struct file *file;
	struct garden_task_range *range;
	long result;
};

static long garden_unmap(struct mm_struct *mm, struct file *file,
			 struct garden_task_range *r)
{
	struct vm_area_struct *vma;
	unsigned long start = r->addr, end = r->addr + r->size, pages = 0;
	VMA_ITERATOR(vmi, mm, r->addr);
	long ret = -EACCES;

	/* Linux fs/ioctl.c, vfs_ioctl: the syscall result fits in int. */
	if (r->size >> PAGE_SHIFT > INT_MAX)
		return -EINVAL;
	mmap_write_lock(mm);
	/* A stack trim may cover holes or fractions of adjacent grants.
	 * for_each_vma_range in linux/mm.h includes intersecting VMAs and
	 * takes an exclusive end. Count only the part of each one removed. */
	for_each_vma_range(vmi, vma, end) {
		if (vma->vm_file != file || !(vma->vm_flags & VM_SHARED))
			goto out;
		pages += (min(vma->vm_end, end) - max(vma->vm_start, start)) >> PAGE_SHIFT;
	}
	ret = do_munmap(mm, r->addr, r->size, NULL);
	if (!ret)
		ret = pages;
out:
	mmap_write_unlock(mm);
	return ret;
}

/* Both operations require the target to be current->mm. vm_mmap uses
 * it for the mapping, and mm/vma.c:vms_complete_munmap_vmas uses it for
 * the VMA count and memory accounting even when do_munmap takes an mm. */
static void garden_map_work(struct work_struct *work)
{
	struct garden_map_job *job = container_of(work, struct garden_map_job, work);
	struct garden_task_range *r = job->range;

	kthread_use_mm(job->mm);
	if (job->op == GARDEN_TASK_MAP) {
		unsigned long addr = vm_mmap(job->file, r->addr, r->size, r->prot,
					     MAP_SHARED | MAP_FIXED_NOREPLACE, r->offset);
		job->result = addr == r->addr ? 0 : (long)addr;
	} else {
		job->result = garden_unmap(job->mm, job->file, r);
	}
	kthread_unuse_mm(job->mm);
}

static long garden_task_ioctl(struct file *file, unsigned int op, unsigned long arg)
{
	struct garden_task_range r;
	struct task_struct *task;
	struct mm_struct *mm;
	unsigned int flags;
	long ret;

	if (op != GARDEN_TASK_MAP && op != GARDEN_TASK_UNMAP)
		return -ENOTTY;
	if (!capable(CAP_SYS_ADMIN) || !(file->f_mode & FMODE_WRITE))
		return -EACCES;
	if (copy_from_user(&r, (void __user *)arg, sizeof(r)))
		return -EFAULT;
	if (!r.addr || !r.size || !PAGE_ALIGNED(r.addr | r.size | r.offset) ||
	    r.addr >= TASK_SIZE || r.size > TASK_SIZE - r.addr)
		return -EINVAL;
	if (op == GARDEN_TASK_MAP) {
		u64 bytes = i_size_read(file_inode(file));

		if (!(r.prot & PROT_READ) || (r.prot & ~(PROT_READ | PROT_WRITE | PROT_EXEC)) ||
		    r.offset > bytes || r.size > bytes - r.offset)
			return -EINVAL;
	} else if (r.prot || r.offset) {
		return -EINVAL;
	}
	task = pidfd_get_task(r.pidfd, &flags);
	if (IS_ERR(task))
		return PTR_ERR(task);
	rcu_read_lock();
	ret = same_thread_group(rcu_dereference(task->real_parent), current) ? 0 : -EPERM;
	rcu_read_unlock();
	/* Confined: the launcher's one seccomp filter (linux/cell/launcher.c).
	 * A task can add filters but never remove one, and that filter refuses
	 * seccomp itself, so a count of one is the launcher's alone. */
	if (!ret && (seccomp_mode(&task->seccomp) != SECCOMP_MODE_FILTER ||
		     atomic_read(&task->seccomp.filter_count) != 1))
		ret = -EPERM;
	mm = ret ? ERR_PTR(ret) : mm_access(task, PTRACE_MODE_ATTACH_REALCREDS);
	put_task_struct(task);
	if (IS_ERR(mm))
		return PTR_ERR(mm);

	struct garden_map_job job = { .op = op, .mm = mm, .file = file, .range = &r };

	INIT_WORK_ONSTACK(&job.work, garden_map_work);
	schedule_work(&job.work);
	flush_work(&job.work);
	destroy_work_on_stack(&job.work);
	ret = job.result;
	mmput(mm);
	return ret;
}
