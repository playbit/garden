/* The optional IPv4 client for eth0 and the initramfs FIFO that wakes it. */
#ifndef LINUX_DHCP_H
#define LINUX_DHCP_H
#define DHCP_DEMAND "/dhcp-start"
void dhcp_boot(void);
void dhcp_request(void);
#endif
