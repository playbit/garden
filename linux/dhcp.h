/* The optional IPv4 client for eth0 and its two initramfs FIFOs: one wakes
 * it, the other is readable while it holds a lease. */
#ifndef LINUX_DHCP_H
#define LINUX_DHCP_H
#define DHCP_DEMAND   "/dhcp-start"
#define DHCP_ACQUIRED "/dhcp-bound"
#define DHCP_RESOLVER "/dhcp-resolver"
void dhcp_boot(void);
void dhcp_request(void);
#endif
