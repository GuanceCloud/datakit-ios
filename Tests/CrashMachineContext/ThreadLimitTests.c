// Copyright 2026 Shanghai Guance Information Technology Co., Ltd.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#include "FTCrashCPU.h"
#include "FTCrashMachineContext.h"
#include "FTCrashStackCursor_MachineContext.h"
#include <stdio.h>
#include <stdlib.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%u threads, line %d: %s\n", enumeratedCount, __LINE__, #condition); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

enum { ANRThreadLimit = 70, CrashThreadCapacity = 1000 };
static thread_t enumeratedThreads[CrashThreadCapacity + 1];
static mach_msg_type_number_t enumeratedCount;
static thread_act_array_t outputThreads;
static mach_msg_type_number_t outputCount;
static bool usesSuspendOutputs;
static mach_msg_type_number_t suspendCalls;
static mach_msg_type_number_t resumeCalls;
static mach_msg_type_number_t portDeallocateCalls;
static unsigned int listDeallocateCalls;

kern_return_t ft_testTaskThreads(task_t task, thread_act_array_t *threads,
                                 mach_msg_type_number_t *count)
{
    CHECK(task == mach_task_self());
    usesSuspendOutputs = threads == &outputThreads;
    *threads = enumeratedThreads;
    *count = enumeratedCount;
    return KERN_SUCCESS;
}

FTCrashThread ftcrashthread_self(void)
{
    return enumeratedThreads[0];
}

void ftcrashcpu_getState(FTCrashMachineContext *context)
{
    (void)context;
}

static bool stopCursor(FTCrashStackCursor *cursor)
{
    (void)cursor;
    return false;
}

void ftcrashsc_initWithMachineContext(FTCrashStackCursor *cursor, int maxStackDepth,
                                     const FTCrashMachineContext *context)
{
    (void)maxStackDepth;
    (void)context;
    *cursor = (FTCrashStackCursor){ .advanceCursor = stopCursor };
}

kern_return_t ft_testThreadSuspend(thread_act_t thread)
{
    CHECK(suspendCalls + 1 < enumeratedCount);
    CHECK(thread == enumeratedThreads[suspendCalls + 1]);
    suspendCalls++;
    return KERN_SUCCESS;
}

kern_return_t ft_testThreadResume(thread_act_t thread)
{
    CHECK(resumeCalls < suspendCalls);
    CHECK(thread == enumeratedThreads[resumeCalls + 1]);
    resumeCalls++;
    return KERN_SUCCESS;
}

kern_return_t ft_testMachPortDeallocate(ipc_space_t task, mach_port_name_t port)
{
    CHECK(task == mach_task_self());
    CHECK(portDeallocateCalls < enumeratedCount);
    CHECK(port == enumeratedThreads[portDeallocateCalls]);
    CHECK(listDeallocateCalls == 0);
    portDeallocateCalls++;
    return KERN_SUCCESS;
}

kern_return_t ft_testVMDeallocate(vm_map_t task, vm_address_t address, vm_size_t size)
{
    CHECK(task == mach_task_self());
    CHECK(address == (vm_address_t)enumeratedThreads);
    CHECK(size == sizeof(*enumeratedThreads) * enumeratedCount);
    CHECK(portDeallocateCalls == enumeratedCount);
    if (usesSuspendOutputs) {
        CHECK(outputThreads == enumeratedThreads);
        CHECK(outputCount == enumeratedCount);
    }
    listDeallocateCalls++;
    return KERN_SUCCESS;
}

static void resetEnumeration(mach_msg_type_number_t count)
{
    enumeratedCount = count;
    suspendCalls = resumeCalls = portDeallocateCalls = listDeallocateCalls = 0;
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        enumeratedThreads[i] = 1000 + i;
    }
}

static void checkANRLimit(mach_msg_type_number_t count)
{
    resetEnumeration(count);
    ftcrashmc_suspendEnvironment_upToMaxSupportedThreads(&outputThreads, &outputCount, ANRThreadLimit);
    if (count == ANRThreadLimit) {
        CHECK(outputThreads == enumeratedThreads);
        CHECK(outputCount == ANRThreadLimit);
        CHECK(suspendCalls == ANRThreadLimit - 1);
        CHECK(resumeCalls == 0);
        CHECK(portDeallocateCalls == 0);
        CHECK(listDeallocateCalls == 0);

        ftcrashmc_resumeEnvironment(&outputThreads, &outputCount);
        CHECK(resumeCalls == ANRThreadLimit - 1);
    } else {
        CHECK(suspendCalls == 0);
        CHECK(resumeCalls == 0);
    }
    CHECK(outputCount == 0);
    CHECK(outputThreads == NULL);
    CHECK(portDeallocateCalls == count);
    CHECK(listDeallocateCalls == 1);
}

static void checkCrashThreadList(mach_msg_type_number_t count, mach_msg_type_number_t crashedIndex)
{
    resetEnumeration(count);
    FTCrashMachineContext context = {0};
    thread_t crashedThread = enumeratedThreads[crashedIndex];
    CHECK(ftcrashmc_getContextForThread(crashedThread, &context, true));
    CHECK(ftcrashmc_getThreadCount(&context) == CrashThreadCapacity);
    CHECK(ftcrashmc_getThreadFromContext(&context) == crashedThread);
    for (int i = 0; i < CrashThreadCapacity - 1; i++) {
        CHECK(ftcrashmc_getThreadAtIndex(&context, i) == enumeratedThreads[i]);
    }
    thread_t expectedLastThread = crashedIndex >= CrashThreadCapacity
        ? crashedThread : enumeratedThreads[CrashThreadCapacity - 1];
    CHECK(ftcrashmc_getThreadAtIndex(&context, CrashThreadCapacity - 1) == expectedLastThread);
    CHECK(portDeallocateCalls == count);
    CHECK(listDeallocateCalls == 1);
}

int main(void)
{
    checkANRLimit(ANRThreadLimit);
    checkANRLimit(ANRThreadLimit + 1);
    puts("PASS: 70 threads take the suspend/resume path; 71 are released without suspension");

    checkCrashThreadList(CrashThreadCapacity, CrashThreadCapacity - 1);
    checkCrashThreadList(CrashThreadCapacity + 1, CrashThreadCapacity);
    checkCrashThreadList(CrashThreadCapacity + 1, 1);
    printf("PASS: %d/%d-thread crash lists are bounded, retain the crashed thread, and release all Mach resources\n",
           CrashThreadCapacity, CrashThreadCapacity + 1);
    return EXIT_SUCCESS;
}
