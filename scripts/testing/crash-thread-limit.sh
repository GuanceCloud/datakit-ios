#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
output="$(mktemp -d)"
trap 'rm -rf "$output"' EXIT

crash_core="$root/Sources/Core/FTRUM/FTCrash/RecordingCore"
base="$root/Sources/Core/BaseUtils"
flags=(-std=gnu11 -Wall -Wextra -Werror -mmacosx-version-min=12.0
  -fsanitize=array-bounds -fno-sanitize-recover=array-bounds
  -I "$crash_core" -I "$base/Base" -I "$base/Thread/include")

# Replace Mach calls in the production object so exact thread counts and
# cleanup can be verified without suspending threads in the test process.
xcrun clang "${flags[@]}" -ffunction-sections -fdata-sections \
  -Dtask_threads=ft_testTaskThreads -Dthread_suspend=ft_testThreadSuspend \
  -Dthread_resume=ft_testThreadResume -Dmach_port_deallocate=ft_testMachPortDeallocate \
  -Dvm_deallocate=ft_testVMDeallocate \
  -c "$crash_core/FTCrashMachineContext.c" -o "$output/machine-context.o"
xcrun clang "${flags[@]}" -Wl,-dead_strip \
  "$root/Tests/CrashMachineContext/ThreadLimitTests.c" "$output/machine-context.o" \
  "$base/Base/FTCrashLogger.c" -o "$output/thread-limit-tests"
"$output/thread-limit-tests"
