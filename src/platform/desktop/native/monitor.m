// Local, unprivileged snapshot helper. One byte requests one versioned frame.
// No paths, command strings, remote targets or process IDs are accepted.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <sys/socket.h>
#include <net/if.h>
#include <net/route.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <unistd.h>

static const int limit = 4096;
// A C comparison is an int. Use explicit JSON booleans for all protocol flags.
static NSNumber *flag(BOOL value) { return value ? @YES : @NO; }
static id missing(void) { return [NSNull null]; }

static NSDictionary *processes(void) {
    int ids[4097];
    int count = proc_listpids(PROC_ALL_PIDS, 0, ids, sizeof(ids)) / (int)sizeof(int);
    BOOL partial = count > limit;
    NSMutableArray *rows = [NSMutableArray array];
    mach_timebase_info_data_t clock;
    mach_timebase_info(&clock);
    double toMs = (double)clock.numer / clock.denom / 1e6;
    for (int i = 0; i < count && i < limit; ++i) {
        int pid = ids[i];
        if (pid <= 0) continue;
        struct proc_bsdinfo b = {0}, end = {0};
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, sizeof b) != sizeof b) {
            partial = YES;
            continue;
        }
        struct proc_taskinfo t = {0};
        int ok = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &t, sizeof t) == sizeof t;
        struct rusage_info_v2 u = {0};
        int usage = proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&u) == 0;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &end, sizeof end) != sizeof end ||
            b.pbi_start_tvsec != end.pbi_start_tvsec || b.pbi_start_tvusec != end.pbi_start_tvusec) {
            partial = YES;
            continue;
        }
        b.pbi_name[sizeof b.pbi_name - 1] = 0;
        b.pbi_comm[sizeof b.pbi_comm - 1] = 0;
        NSString *name = [NSString stringWithUTF8String:b.pbi_name[0] ? b.pbi_name : b.pbi_comm];
        [rows addObject:@[@(pid), @(b.pbi_start_tvsec * 1000000ULL + b.pbi_start_tvusec),
            name ?: @"Unnamed", @(b.pbi_ppid), ok ? @(t.pti_threadnum) : missing(),
            usage ? @((u.ri_user_time + u.ri_system_time) * toMs) : missing(),
            usage ? @(u.ri_resident_size) : (ok ? @(t.pti_resident_size) : missing()),
            usage ? @(u.ri_phys_footprint) : missing()]];
    }
    return @{@"rows":rows, @"partial":flag(partial)};
}

static NSDictionary *memory(void) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    vm_statistics64_data_t v = {0};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&v, &count) == KERN_SUCCESS) {
        uint64_t page = (uint64_t)getpagesize();
        out[@"cache"] = @(v.external_page_count * page);
        out[@"wired"] = @(v.wire_count * page);
        out[@"compressed"] = @(v.compressor_page_count * page);
        out[@"swapIn"] = @(v.swapins * page);
        out[@"swapOut"] = @(v.swapouts * page);
    }
    mach_port_deallocate(mach_task_self(), host);
    struct xsw_usage swap = {0};
    size_t size = sizeof swap;
    if (!sysctlbyname("vm.swapusage", &swap, &size, NULL, 0)) {
        out[@"swapUsed"] = @(swap.xsu_used);
        out[@"swapTotal"] = @(swap.xsu_total);
    }
    int level = 0;
    size = sizeof level;
    if (!sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, NULL, 0))
        out[@"pressure"] = @(level);
    return out;
}

static NSArray *volumes(void) {
    struct statfs *list = NULL;
    int count = getmntinfo(&list, MNT_NOWAIT);
    NSMutableArray *rows = [NSMutableArray array];
    for (int i = 0; i < count && rows.count < 32; ++i) {
        const struct statfs *s = &list[i];
        if (!(s->f_flags & MNT_LOCAL) || !s->f_blocks || strncmp(s->f_mntfromname,"/dev/disk",9)) continue;
        // Never send mount points or user-assigned volume names.
        NSString *name = [NSString stringWithUTF8String:s->f_mntfromname + 5];
        if (!name || strspn(s->f_mntfromname + 9, "0123456789s") != strlen(s->f_mntfromname + 9)) continue;
        [rows addObject:@[name, @(s->f_blocks*s->f_bsize), @(s->f_bavail*s->f_bsize)]];
    }
    return rows;
}

static NSArray *network(void) {
    NSMutableArray *out = [NSMutableArray array];
    int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
    size_t n = 0;
    if (sysctl(mib, 6, NULL, &n, NULL, 0) || !n || n > 2*1024*1024) return out;
    NSMutableData *buf = [NSMutableData dataWithLength:n];
    if (sysctl(mib, 6, buf.mutableBytes, &n, NULL, 0)) return out;
    const char *ptr = buf.bytes;
    for (size_t offset = 0; offset + 4 <= n && out.count < 64;) {
        const struct if_msghdr2 *h = (const struct if_msghdr2 *)(ptr + offset);
        if (h->ifm_msglen < 4 || h->ifm_msglen > n-offset) break;
        offset += h->ifm_msglen;
        if (h->ifm_type != RTM_IFINFO2 || h->ifm_msglen < sizeof(*h)) continue;
        char name[IF_NAMESIZE];
        if (!if_indextoname(h->ifm_index, name)) continue;
        const struct if_data64 *d = &h->ifm_data;
        [out addObject:@[@(h->ifm_index), [NSString stringWithUTF8String:name] ?: @"if",
            flag((h->ifm_flags & IFF_LOOPBACK) != 0), @(d->ifi_ibytes), @(d->ifi_obytes),
            @(d->ifi_ipackets), @(d->ifi_opackets), @(d->ifi_ierrors + d->ifi_oerrors), @(d->ifi_iqdrops)]];
    }
    return out;
}

static NSArray *disks(void) {
    NSMutableArray *out = [NSMutableArray array];
    io_iterator_t iter;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter)
        != KERN_SUCCESS) return out;
    io_object_t item;
    while (out.count < 32 && (item = IOIteratorNext(iter))) {
        uint64_t key;
        NSDictionary *s = CFBridgingRelease(IORegistryEntryCreateCFProperty(item, CFSTR("Statistics"),
                                                                           kCFAllocatorDefault, 0));
        if ([s isKindOfClass:[NSDictionary class]] && IORegistryEntryGetRegistryEntryID(item, &key) == KERN_SUCCESS
            && s[@"Bytes (Read)"] && s[@"Bytes (Write)"]) {
            [out addObject:@[[NSString stringWithFormat:@"%llu", (unsigned long long)key],
                s[@"Bytes (Read)"],s[@"Bytes (Write)"],s[@"Operations (Read)"] ?: missing(),
                s[@"Operations (Write)"] ?: missing(),s[@"Total Time (Read)"] ?: missing(),
                s[@"Total Time (Write)"] ?: missing()]];
        }
        IOObjectRelease(item);
    }
    IOObjectRelease(iter);
    return out;
}

int main(void) {
    @autoreleasepool {
        NSMutableArray *devices = [NSMutableArray array];
        for (id<MTLDevice> gpu in MTLCopyAllDevices()) {
            if (devices.count >= 16) break;
            [devices addObject:@[gpu.name, flag(gpu.hasUnifiedMemory)]];
        }
        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        double ms = (double)timebase.numer / timebase.denom / 1e6;
        while (getchar() == '1') @autoreleasepool {
            double start = mach_absolute_time() * ms;
            NSDictionary *vm = memory();
            NSArray *net = network(), *block = disks();
            double middle = mach_absolute_time() * ms;
            NSDictionary *table = processes();
            double end = mach_absolute_time() * ms;
            NSDictionary *frame = @{@"v":@1, @"memory":vm, @"network":net,
                @"volumes":volumes(), @"disks":block, @"gpu":devices, @"process":table,
                @"ioAt":@((start + middle) / 2), @"processAt":@((middle + end) / 2)};
            NSData *json = [NSJSONSerialization dataWithJSONObject:frame options:0 error:NULL];
            if (!json || json.length > 2097152) return 1;
            fwrite(json.bytes, 1, json.length, stdout);
            putchar('\n');
            if (fflush(stdout)) break;
        }
    }
    return 0;
}
