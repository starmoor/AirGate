#pragma once

#import <netinet/in.h>
#import <sys/types.h>

#ifndef NET_RT_DUMP
#define NET_RT_DUMP  1
#endif

#ifndef NET_RT_FLAGS
#define NET_RT_FLAGS 2
#endif

#ifndef RTM_VERSION
#define RTM_VERSION  5
#endif

#ifndef RTM_ADD
#define RTM_ADD      0x1
#define RTM_DELETE   0x2
#define RTM_CHANGE   0x3
#define RTM_GET      0x4
#endif

#ifndef IFT_ETHER
#define IFT_ETHER    0x6
#endif

#ifndef SIOCSIFLLADDR
#define SIOCSIFLLADDR _IOW('i', 60, struct ifreq)
#endif

#ifndef RTF_UP
#define RTF_UP       0x1
#define RTF_GATEWAY  0x2
#define RTF_HOST     0x4
#define RTF_STATIC   0x800
#endif

#ifndef RTF_LLINFO
#define RTF_LLINFO 0x400
#endif

#ifndef RTA_DST
#define RTA_DST      0x1
#define RTA_GATEWAY  0x2
#define RTA_NETMASK  0x4
#endif

#ifndef RTAX_DST
#define RTAX_DST     0
#define RTAX_GATEWAY 1
#define RTAX_NETMASK 2
#define RTAX_MAX     8
#endif

#ifndef ROUNDUP
#define ROUNDUP(a) ((a) > 0 ? (1 + (((a) - 1) | (sizeof(uint32_t) - 1))) : sizeof(uint32_t))
#endif

struct ag_rt_metrics {
    u_int32_t rmx_locks;
    u_int32_t rmx_mtu;
    u_int32_t rmx_hopcount;
    int32_t   rmx_expire;
    u_int32_t rmx_recvpipe;
    u_int32_t rmx_sendpipe;
    u_int32_t rmx_ssthresh;
    u_int32_t rmx_rtt;
    u_int32_t rmx_rttvar;
    u_int32_t rmx_pksent;
    u_int32_t rmx_filler[4];
};

struct ag_rt_msghdr {
    u_short rtm_msglen;
    u_char  rtm_version;
    u_char  rtm_type;
    u_short rtm_index;
    int     rtm_flags;
    int     rtm_addrs;
    pid_t   rtm_pid;
    int     rtm_seq;
    int     rtm_errno;
    int     rtm_use;
    u_int32_t rtm_inits;
    struct ag_rt_metrics rtm_rmx;
};

struct ag_sockaddr_inarp {
    u_char  sin_len;
    u_char  sin_family;
    u_short sin_port;
    struct  in_addr sin_addr;
    struct  in_addr sin_srcaddr;
    u_short sin_tos;
    u_short sin_other;
};

// XNU BPF ABI (matches macOS/iOS net/bpf.h)
#import <net/if.h>
#import <sys/ioccom.h>

#define AG_BIOCGBLEN     _IOR('B', 102, u_int)
#define AG_BIOCSBLEN     _IOWR('B', 102, u_int)
#define AG_BIOCGDLT      _IOR('B', 106, u_int)
#define AG_BIOCSETIF     _IOW('B', 108, struct ifreq)
#define AG_BIOCIMMEDIATE _IOW('B', 112, u_int)
#define AG_DLT_EN10MB    1
#define AG_BPF_ALIGNMENT sizeof(int32_t)
#define AG_BPF_WORDALIGN(x) (((x) + (AG_BPF_ALIGNMENT - 1)) & ~(AG_BPF_ALIGNMENT - 1))

struct ag_bpf_timeval {
    int32_t tv_sec;
    int32_t tv_usec;
};

struct ag_bpf_hdr {
    struct ag_bpf_timeval bh_tstamp;
    uint32_t bh_caplen;
    uint32_t bh_datalen;
    uint16_t bh_hdrlen;
};
