// O3 apparatus. Run through resource-and-mainactor-proof.sh's J1 identity guard.
#include <errno.h>
#include <inttypes.h>
#include <libproc.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

struct process_sample {
    uint64_t start_time;
    uint64_t user_ns;
    uint64_t system_ns;
    uint64_t package_idle_wakeups;
    uint64_t interrupt_wakeups;
};

static bool read_sample(pid_t pid, struct process_sample *sample) {
    struct rusage_info_v4 usage = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage) != 0) {
        perror("proc_pid_rusage");
        return false;
    }
    if (usage.ri_proc_start_abstime == 0 || usage.ri_proc_exit_abstime != 0) {
        fputs("Process start was unavailable or the process exited\n", stderr);
        return false;
    }
    *sample = (struct process_sample){
        .start_time = usage.ri_proc_start_abstime,
        .user_ns = usage.ri_user_time,
        .system_ns = usage.ri_system_time,
        .package_idle_wakeups = usage.ri_pkg_idle_wkups,
        .interrupt_wakeups = usage.ri_interrupt_wkups,
    };
    return true;
}

static bool same_incarnation(struct process_sample start, struct process_sample end) {
    return start.start_time == end.start_time && start.user_ns <= end.user_ns &&
           start.system_ns <= end.system_ns && start.package_idle_wakeups <= end.package_idle_wakeups &&
           start.interrupt_wakeups <= end.interrupt_wakeups;
}

static void print_sample(struct process_sample sample) {
    printf("{\"startAbstime\":%" PRIu64 ",\"userNs\":%" PRIu64 ",\"systemNs\":%" PRIu64
           ",\"packageIdleWakeups\":%" PRIu64 ",\"interruptWakeups\":%" PRIu64 "}",
           sample.start_time, sample.user_ns, sample.system_ns,
           sample.package_idle_wakeups, sample.interrupt_wakeups);
}

static int self_test(void) {
    struct process_sample start = {.start_time = 100, .package_idle_wakeups = 3};
    struct process_sample end = {.start_time = 100, .package_idle_wakeups = 4};
    struct process_sample replaced = {.start_time = 200, .package_idle_wakeups = 4};
    struct process_sample current;
    if (!same_incarnation(start, end) || same_incarnation(start, replaced) ||
        same_incarnation(end, start) || !read_sample(getpid(), &current)) {
        return 1;
    }
    puts("4 passed, 0 failed; live self-PID read and incarnation/counter guards");
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
        return self_test();
    }
    if (argc != 2) {
        fputs("Usage: proc-rusage-idle PID | --self-test\n", stderr);
        return 2;
    }
    char *end_of_pid;
    errno = 0;
    long pid_value = strtol(argv[1], &end_of_pid, 10);
    pid_t pid = (pid_t)pid_value;
    if (errno != 0 || pid < 1 || pid != pid_value || *end_of_pid != '\0') {
        fputs("Invalid PID\n", stderr);
        return 2;
    }

    struct process_sample start, end;
    struct timespec started, finished, interval = {.tv_sec = 60};
    if (!read_sample(pid, &start)) {
        return 1;
    }
    if (clock_gettime(CLOCK_MONOTONIC, &started) != 0 ||
        nanosleep(&interval, NULL) != 0 ||
        clock_gettime(CLOCK_MONOTONIC, &finished) != 0) {
        perror("Idle interval");
        return 1;
    }
    if (!read_sample(pid, &end)) {
        return 1;
    }
    double elapsed = (double)(finished.tv_sec - started.tv_sec) +
                     (double)(finished.tv_nsec - started.tv_nsec) / 1e9;
    if (!same_incarnation(start, end) || elapsed < 60.0) {
        fputs("Invalid interval, replaced process or decreased counter\n", stderr);
        return 1;
    }
    double cpu_percent = ((double)(end.user_ns - start.user_ns) +
                          (double)(end.system_ns - start.system_ns)) / 1e9 / elapsed * 100.0;
    printf("{\"pid\":%d,\"elapsedSeconds\":%.9f,\"cpuPercentOfOneCore\":%.9f,", pid, elapsed, cpu_percent);
    printf("\"packageIdleWakeupsPerSecond\":%.9f,\"interruptWakeupsPerSecond\":%.9f,",
           (double)(end.package_idle_wakeups - start.package_idle_wakeups) / elapsed,
           (double)(end.interrupt_wakeups - start.interrupt_wakeups) / elapsed);
    fputs("\"before\":", stdout);
    print_sample(start);
    fputs(",\"after\":", stdout);
    print_sample(end);
    puts("}");
    return 0;
}
