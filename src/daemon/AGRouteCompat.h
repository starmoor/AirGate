#pragma once

#import <netinet/in.h>
#import <sys/types.h>

#ifndef NET_RT_FLAGS
#define NET_RT_FLAGS 2
#endif

#ifndef RTF_LLINFO
#define RTF_LLINFO 0x400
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
