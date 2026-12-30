# Boot of a verified installation

## Raspberry Pi 5

Over three rounds bypassing the selector, the median first Home flip
on Linux's monotonic clock took 2.304 s with the service (ae23c3ed5)
and 2.319 s with the direct grant (8d9f9a8c2) on a fresh store. With a
saved run the medians were 2.616 s and 2.641 s. The ranges overlapped.
The direct grant reduced median microSD reads by 0.41 and 0.59 MiB
respectively. A separate idle check found 80 KiB resident in the service.
[Dec 29, paired boots and recovery](../pi5-installation-grant.md)

## M4 Pro

From the start of `vzrun` to a ready Source on a fresh disk: 326 ms at the
median of 40 boots on a busy Mac mini. Replacing the Linux process that read
the installation's key with a message from Bedrock changed this by less than
its spread.

- [Dec 29, installation grant](../installation-grant.md)
