// Scheduling is opt-in and belongs to the CLI process, never to an embedder.
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "moonbit.h"

#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <mach/mach.h>
#include <pthread/qos.h>
#elif defined(_WIN32)
#include <windows.h>
#elif defined(__linux__)
#include <errno.h>
#include <linux/sched.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>
#if defined(SCHED_FLAG_UTIL_CLAMP_MIN) && defined(SYS_sched_setattr)
#include <linux/sched/types.h>
#endif
#endif

// Return 0 for unavailable, 1 for partial success and 2 for full success.
MOONBIT_FFI_EXPORT int32_t wasmoon_cli_apply_priority(void) {
  int applied = 0;
  int requested = 2;
#if defined(__APPLE__) && TARGET_OS_OSX
  task_category_policy_data_t category = { .role = TASK_FOREGROUND_APPLICATION };
  applied += task_policy_set(mach_task_self(), TASK_CATEGORY_POLICY,
                             (task_policy_t)&category,
                             TASK_CATEGORY_POLICY_COUNT) == KERN_SUCCESS;
  applied += pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0) == 0;
#elif defined(_WIN32)
  requested = 3;
  HANDLE process = GetCurrentProcess();
  HANDLE thread = GetCurrentThread();
  DWORD cls = GetPriorityClass(process);
  applied += cls == ABOVE_NORMAL_PRIORITY_CLASS || cls == HIGH_PRIORITY_CLASS ||
             cls == REALTIME_PRIORITY_CLASS ||
             SetPriorityClass(process, ABOVE_NORMAL_PRIORITY_CLASS);
  int priority = GetThreadPriority(thread);
  applied += (priority != THREAD_PRIORITY_ERROR_RETURN &&
              priority >= THREAD_PRIORITY_ABOVE_NORMAL) ||
             SetThreadPriority(thread, THREAD_PRIORITY_ABOVE_NORMAL);
  PROCESS_POWER_THROTTLING_STATE power = {0};
  power.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
  power.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
  applied += SetProcessInformation(process, ProcessPowerThrottling, &power,
                                   sizeof(power)) != 0;
#elif defined(__linux__)
  // Preserve the scheduler policy, parameters and any existing utilization cap.
#if defined(SCHED_FLAG_UTIL_CLAMP_MIN) && defined(SYS_sched_setattr)
  struct sched_attr attr = {0};
  if (syscall(SYS_sched_getattr, 0, &attr, sizeof(attr), 0) == 0 &&
      attr.sched_util_max > 0) {
    attr.sched_flags |= SCHED_FLAG_KEEP_ALL | SCHED_FLAG_UTIL_CLAMP_MIN;
    attr.sched_util_min = attr.sched_util_max;
    applied += syscall(SYS_sched_setattr, 0, &attr, 0) == 0;
  }
#endif
  // Raising priority may be denied independently of the utilization hint.
  errno = 0;
  int current = getpriority(PRIO_PROCESS, 0);
  if (errno == 0) {
    applied += current <= -5 || setpriority(PRIO_PROCESS, 0, -5) == 0;
  }
#endif
  return applied == requested ? 2 : applied != 0;
}
