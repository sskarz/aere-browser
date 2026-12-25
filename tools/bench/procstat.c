// procstat: sums memory, CPU time, wakeups and energy over every process a browser is responsible for.
//
//   procstat <root pid>...        → one JSON object on stdout
//
// A process belongs to the browser when its pid is a root, its parent chain reaches a root (Chrome helpers,
// Firefox/Zen content processes), or macOS says a root is responsible for it (WebKit's XPC services:
// WebContent, Networking, GPU — launched by launchd, so their parent is 1). Needs no root privileges:
// proc_pid_rusage works on the user's own processes.
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <mach/mach_time.h>

typedef int (*resp_fn)(pid_t);

static int ppid_of(pid_t pid) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info) return -1;
    return (int)info.pbi_ppid;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: procstat <root pid>...\n"); return 64; }
    int nroots = argc - 1;
    pid_t *roots = calloc(nroots, sizeof(pid_t));
    for (int i = 0; i < nroots; i++) roots[i] = (pid_t)atoi(argv[i + 1]);
    resp_fn responsible = (resp_fn)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");

    int count = proc_listallpids(NULL, 0);
    pid_t *pids = calloc(count + 64, sizeof(pid_t));
    count = proc_listallpids(pids, (count + 64) * sizeof(pid_t));

    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    unsigned long long footprint = 0, resident = 0, cpu_ns = 0, idle_wakeups = 0, int_wakeups = 0, energy_nj = 0, disk_read = 0, disk_written = 0;
    int nprocs = 0, webcontent = 0;
    printf("{\"processes\":[");
    for (int i = 0; i < count; i++) {
        pid_t pid = pids[i];
        if (pid <= 1) continue;
        int mine = 0;
        pid_t p = pid;
        for (int depth = 0; depth < 16 && p > 1 && !mine; depth++) {
            for (int r = 0; r < nroots; r++) if (p == roots[r]) mine = 1;
            if (!mine) p = ppid_of(p);
        }
        if (!mine && responsible) {
            pid_t owner = responsible(pid);
            for (int r = 0; r < nroots; r++) if (owner == roots[r]) mine = 1;
        }
        if (!mine) continue;
        struct rusage_info_v6 ru;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ru) != 0) continue;
        // The executable's own name: proc_name stops at 31 characters ("Google Chrome Helper (Aperitif ").
        char path[PROC_PIDPATHINFO_MAXSIZE] = {0}, short_name[PROC_PIDPATHINFO_MAXSIZE] = {0};
        const char *name = proc_pidpath(pid, path, sizeof path) > 0 ? strrchr(path, '/') : NULL;
        if (name) name++;
        else { proc_name(pid, short_name, sizeof short_name); name = short_name; }
        if (strstr(name, "WebContent") || strstr(name, "Renderer") || strstr(name, "plugin-container")
            || strstr(name, "contentproc")) webcontent++;
        // ri_user_time / ri_system_time are Mach absolute-time ticks (41.67 ns on Apple silicon).
        footprint += ru.ri_phys_footprint;
        resident += ru.ri_resident_size;
        cpu_ns += (ru.ri_user_time + ru.ri_system_time) * tb.numer / tb.denom;
        idle_wakeups += ru.ri_pkg_idle_wkups;
        int_wakeups += ru.ri_interrupt_wkups;
        energy_nj += ru.ri_energy_nj;
        disk_read += ru.ri_diskio_bytesread;
        disk_written += ru.ri_diskio_byteswritten;
        printf("%s{\"pid\":%d,\"name\":\"%s\",\"footprint\":%llu,\"cpuNs\":%llu,\"idleWakeups\":%llu,"
               "\"interruptWakeups\":%llu,\"energyNJ\":%llu,\"diskRead\":%llu,\"diskWritten\":%llu}", nprocs ? "," : "", pid, name,
               ru.ri_phys_footprint, (ru.ri_user_time + ru.ri_system_time) * tb.numer / tb.denom,
               ru.ri_pkg_idle_wkups, ru.ri_interrupt_wkups, ru.ri_energy_nj, ru.ri_diskio_bytesread, ru.ri_diskio_byteswritten);
        nprocs++;
    }
    printf("],\"count\":%d,\"webContent\":%d,\"footprint\":%llu,\"resident\":%llu,\"cpuNs\":%llu,"
           "\"idleWakeups\":%llu,\"interruptWakeups\":%llu,\"energyNJ\":%llu,\"diskRead\":%llu,\"diskWritten\":%llu}\n",
           nprocs, webcontent, footprint, resident, cpu_ns, idle_wakeups, int_wakeups, energy_nj, disk_read, disk_written);
    return 0;
}
