//
//  CrashHandlerReinstallTests.m
//
//  Copyright 2026 Shanghai Guance Information Technology Co., Ltd.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
//

#import <Foundation/Foundation.h>
#include "FTCrashLogger.h"
#include "FTCrashMachineContext.h"
#include "FTCrashMonitorAPI.h"
#include "FTCrashMonitor_MachException.h"
#include "FTCrashMonitor_NSException.h"
#include "FTCrashMonitor_Signal.h"
#include "FTCrashStackCursor_Backtrace.h"
#include "FTCrashStackCursor_MachineContext.h"
#include "FTCrashStackCursor_SelfThread.h"
#include "FTCrashThread.h"
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ucontext.h>
#include <sys/wait.h>
#include <unistd.h>

uint64_t ft_earlyCrashNow(void) { return 0; }
void ft_asyncLogC(__unused int levelType, __unused const char *level, __unused const char *file,
                  __unused const char *function, __unused int line, __unused const char *fmt, ...) {}
FTCrashMonitorAPI *ftcrashcm_machexception_getAPI(void)
{
    static FTCrashMonitorAPI api = { 0 };
    ftcrashcma_initAPI(&api);
    return &api;
}
bool ftcrashmc_getContextForSignal(__unused void *userContext, __unused struct FTCrashMachineContext *context)
{
    return false;
}
bool ftcrashmc_getContextForThread(__unused FTCrashThread thread, __unused struct FTCrashMachineContext *context,
                                 __unused bool isCrashedContext)
{
    return false;
}
void ftcrashsc_initSelfThread(__unused FTCrashStackCursor *cursor, __unused int skipEntries) {}
void ftcrashsc_initWithBacktrace(__unused FTCrashStackCursor *cursor, __unused const uintptr_t *backtrace,
                                __unused int backtraceLength, __unused int skipEntries) {}
void ftcrashsc_initWithMachineContext(__unused FTCrashStackCursor *cursor, __unused int maxStackDepth,
                                     __unused const struct FTCrashMachineContext *machineContext) {}
FTCrashThread ftcrashthread_self(void) { return 0; }

static FTCrashMonitorAPI *exceptionAPI;
static FTCrashMonitorAPI *signalAPI;
static FTCrash_MonitorContext reportContext;
static int outFD;
static void *faultAddress;
static int originalSignalCode;
static const void *originalContext;
static struct sigaction savedSignal;
static struct sigaction foreignAction;
static NSUncaughtExceptionHandler *savedException;
static NSException *originalException;
static bool termHandlerReenters;
static volatile sig_atomic_t unreportedTermCalls;

static void emit(char value) { (void)write(outFD, &value, 1); }

static FTCrash_MonitorContext *notifyException(__unused thread_t thread, FTCrash_ExceptionHandlingRequirements requirements)
{
    reportContext = (FTCrash_MonitorContext){ .requirements = requirements };
    return &reportContext;
}

static void recordCrash(FTCrash_MonitorContext *context)
{
    originalContext = context->signal.userContext;
    originalSignalCode = context->signal.sigcode;
    emit(context->requirements.shouldWriteReport ? 'F' : 'T');
    // The production coordinator disables the monitors for fatal events, including skipped reports.
    if (context->requirements.isFatal) {
        signalAPI->setEnabled(false);
        exceptionAPI->setEnabled(false);
    }
}

static void handleForeignFault(int sig, siginfo_t *info, void *context)
{
    bool original = context == originalContext && info->si_signo == sig && info->si_addr == faultAddress &&
                    info->si_code == originalSignalCode && info->si_code > 0 &&
                    ((ucontext_t *)context)->uc_mcontext != NULL;
    emit(original ? 'P' : 'X');
    if (!original) {
        _exit(14);
    }
    // The faulting instruction would retry if this handler returned.
    struct sigaction action = { .sa_handler = SIG_DFL };
    sigemptyset(&action.sa_mask);
    sigaction(sig, &action, NULL);
    raise(sig);
}

static void forwardToSavedSignal(int sig, siginfo_t *info, void *context)
{
    emit('P');
    savedSignal.sa_sigaction(sig, info, context);
}

static void forwardTwiceToSavedSignal(int sig, siginfo_t *info, void *context)
{
    forwardToSavedSignal(sig, info, context);
    forwardToSavedSignal(sig, info, context);
}

static void handleFirstSignal(int sig)
{
    emit('A');
    struct sigaction action = { .sa_handler = SIG_DFL };
    sigemptyset(&action.sa_mask);
    sigaction(sig, &action, NULL);
    raise(sig);
}

static void handleFirstSignalInfo(int sig, __unused siginfo_t *info, __unused void *context)
{
    handleFirstSignal(sig);
}

static void handleForeignSignal(int sig, siginfo_t *info, void *context)
{
    forwardToSavedSignal(sig, info, context);
    // A callback can reinstall itself after invoking a saved SDK handler.
    sigaction(sig, &foreignAction, NULL);
    raise(sig);
}

static void handleFirstException(__unused NSException *exception) { emit('A'); }

static void handleForeignException(NSException *exception)
{
    emit(exception == originalException ? 'P' : 'X');
    if (savedException != NULL) {
        savedException(exception);
    }
}

static void handleTerm(__unused int sig) { emit('H'); }
static void handleOriginalPipe(__unused int sig)
{
    sigset_t mask;
    bool maskPreserved = pthread_sigmask(SIG_BLOCK, NULL, &mask) == 0 && sigismember(&mask, SIGUSR1) == 1;
    emit(maskPreserved ? 'I' : 'X');
}
static void handleOriginalPipeInfo(int sig, siginfo_t *info, void *context)
{
    const bool forwardedOriginal = sig == SIGPIPE && info->si_signo == SIGPIPE &&
        info->si_code == originalSignalCode && context != NULL && context == originalContext;
    if (!forwardedOriginal) {
        emit('X');
        return;
    }
    handleOriginalPipe(sig);
}

static void handleDisplacedIll(__unused int sig, __unused siginfo_t *info, __unused void *context) { emit('P'); }
static void handleLateAbort(int sig) { emit(sig == SIGABRT ? 'O' : 'X'); }

static void handleReturningIll(int sig, siginfo_t *info, void *context)
{
    const bool forwardedOriginal = sig == SIGILL && info->si_signo == SIGILL &&
        info->si_code == originalSignalCode && context != NULL && context == originalContext;
    emit(forwardedOriginal ? 'I' : 'X');
}

static void handleUnreportedTerm(int sig, siginfo_t *info, void *context)
{
    if (++unreportedTermCalls > 1) {
        emit('H');
        return;
    }

    const bool forwardedOriginal = sig == SIGTERM && info->si_signo == SIGTERM &&
        info->si_code == originalSignalCode && context != NULL && context == originalContext;
    const bool monitorsDisabled = !signalAPI->isEnabled() && !exceptionAPI->isEnabled();
    emit(forwardedOriginal && monitorsDisabled ? 'H' : 'X');

    if (termHandlerReenters) {
        savedSignal.sa_sigaction(sig, info, context);
    }
}

static void restoreAndRedeliverSignal(int sig)
{
    emit('H');
    sigaction(sig, &savedSignal, NULL);
    raise(sig);
}

static void abortFromTermHandler(__unused int sig)
{
    emit('H');
    abort();
}

static void reinstall(void)
{
    ftcrashcm_nsexception_reinstallHandler();
    ftcrashcm_signal_reinstallHandlers();
}

typedef enum {
    Fault,
    FaultAfterSecondReinstall,
    DisabledTerm,
    DisabledTermReentry,
    DeferredTermReentry,
    AbortDuringTermForwarding,
    RestoreSignalsAfterTerm,
    PreserveLateHandlerOnOriginalChain,
    EnabledTerm,
    PipeHandlerReturns,
    PipeHandlerReentry,
    ChainedPipeHandlerReturns,
    ChainedPipeHandlerReentry,
    DeferredPipeReentry,
    NestedPipeReentry,
    InfoHandlerReturns,
    LegacyHandlerReturns,
    SignalReentry,
    SignalReentryAfterSecondReinstall,
    SignalWithoutReinstall,
    ExceptionReentry,
    ExceptionAfterSecondReinstall,
    ExceptionWithoutReinstall,
} Scenario;

static void runChild(Scenario scenario)
{
    alarm(5);
    FTCrash_ExceptionHandlerCallbacks callbacks = { .notify = notifyException, .handle = recordCrash };
    exceptionAPI = ftcrashcm_nsexception_getAPI();
    signalAPI = ftcrashcm_signal_getAPI();
    exceptionAPI->init(&callbacks);
    signalAPI->init(&callbacks);
    reinstall(); // Crash collection has not started yet.
    exceptionAPI->setEnabled(true);
    if (scenario == SignalWithoutReinstall) {
        struct sigaction firstAction = { .sa_handler = handleFirstSignal };
        sigemptyset(&firstAction.sa_mask);
        assert(sigaction(SIGSEGV, &firstAction, NULL) == 0);
    }
    if (scenario == AbortDuringTermForwarding) {
        struct sigaction abortAction = { .sa_handler = handleFirstSignal };
        sigemptyset(&abortAction.sa_mask);
        assert(sigaction(SIGABRT, &abortAction, NULL) == 0);
    }
    if (scenario == RestoreSignalsAfterTerm || scenario == PreserveLateHandlerOnOriginalChain) {
        struct sigaction pipeAction = { .sa_handler = handleOriginalPipe };
        sigemptyset(&pipeAction.sa_mask);
        sigaddset(&pipeAction.sa_mask, SIGUSR1);
        assert(sigaction(SIGPIPE, &pipeAction, NULL) == 0);
    }
    const bool chainedPipe = scenario == ChainedPipeHandlerReturns || scenario == ChainedPipeHandlerReentry ||
        scenario == DeferredPipeReentry || scenario == NestedPipeReentry;
    if (chainedPipe) {
        struct sigaction pipeAction = { .sa_sigaction = handleOriginalPipeInfo, .sa_flags = SA_SIGINFO };
        sigemptyset(&pipeAction.sa_mask);
        sigaddset(&pipeAction.sa_mask, SIGUSR1);
        assert(sigaction(SIGPIPE, &pipeAction, NULL) == 0);
    }
    signalAPI->setEnabled(true);

    if (scenario == ExceptionReentry || scenario == ExceptionAfterSecondReinstall ||
        scenario == ExceptionWithoutReinstall) {
        if (scenario == ExceptionAfterSecondReinstall) {
            NSSetUncaughtExceptionHandler(handleFirstException);
            reinstall();
        }
        savedException = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(handleForeignException);
        if (scenario != ExceptionWithoutReinstall) {
            reinstall();
            reinstall();
        }
        @autoreleasepool {
            originalException = [NSException exceptionWithName:@"Test" reason:@"Handler forwarding" userInfo:nil];
            @throw originalException;
        }
    }

    if (scenario == DisabledTerm || scenario == DisabledTermReentry) {
        termHandlerReenters = scenario == DisabledTermReentry;
        struct sigaction termAction = { .sa_sigaction = handleUnreportedTerm, .sa_flags = SA_SIGINFO | SA_RESTART };
        sigemptyset(&termAction.sa_mask);
        sigaddset(&termAction.sa_mask, SIGUSR1);
        assert(sigaction(SIGTERM, &termAction, &savedSignal) == 0);
        assert(sigaction(SIGTERM, NULL, &termAction) == 0);
        reinstall();
        reinstall();
        raise(SIGTERM);
        emit('R');
        // A new SIGTERM goes directly to the restored third-party handler.
        struct sigaction restoredAction;
        assert(sigaction(SIGTERM, NULL, &restoredAction) == 0);
        assert(restoredAction.sa_flags == termAction.sa_flags);
        assert(restoredAction.sa_sigaction == termAction.sa_sigaction);
        assert(sigismember(&restoredAction.sa_mask, SIGUSR1) == 1);
        raise(SIGTERM);
        emit('R');
        // The process remains alive with Crash monitoring disabled.
        raise(SIGSEGV);
        _exit(10);
    }

    if (scenario == DeferredTermReentry || scenario == AbortDuringTermForwarding) {
        if (scenario == DeferredTermReentry) {
            struct sigaction firstAction = { .sa_handler = handleFirstSignal };
            sigemptyset(&firstAction.sa_mask);
            assert(sigaction(SIGTERM, &firstAction, NULL) == 0);
            reinstall();
        }
        struct sigaction termAction = {
            .sa_handler = scenario == DeferredTermReentry ? restoreAndRedeliverSignal : abortFromTermHandler
        };
        sigemptyset(&termAction.sa_mask);
        assert(sigaction(SIGTERM, &termAction, &savedSignal) == 0);
        reinstall();
        raise(SIGTERM);
        _exit(15);
    }

    if (scenario == RestoreSignalsAfterTerm) {
        struct sigaction illAction = { .sa_sigaction = handleDisplacedIll, .sa_flags = SA_SIGINFO | SA_RESTART };
        sigemptyset(&illAction.sa_mask);
        sigaddset(&illAction.sa_mask, SIGUSR1);
        assert(sigaction(SIGILL, &illAction, NULL) == 0);
        assert(sigaction(SIGILL, NULL, &illAction) == 0);

        struct sigaction termAction = { .sa_handler = handleTerm };
        sigemptyset(&termAction.sa_mask);
        assert(sigaction(SIGTERM, &termAction, NULL) == 0);
        struct sigaction abortAction = { .sa_handler = handleFirstSignal };
        sigemptyset(&abortAction.sa_mask);
        assert(sigaction(SIGABRT, &abortAction, NULL) == 0);
        reinstall();

        abortAction.sa_handler = handleLateAbort;
        sigemptyset(&abortAction.sa_mask);
        assert(sigaction(SIGABRT, &abortAction, NULL) == 0);

        raise(SIGTERM);
        emit('R');
        struct sigaction currentAction;
        assert(sigaction(SIGPIPE, NULL, &currentAction) == 0);
        assert(!(currentAction.sa_flags & SA_SIGINFO) && currentAction.sa_handler == handleOriginalPipe);
        assert(sigaction(SIGILL, NULL, &currentAction) == 0);
        assert(currentAction.sa_flags == illAction.sa_flags && currentAction.sa_sigaction == handleDisplacedIll);
        assert(sigismember(&currentAction.sa_mask, SIGUSR1) == 1);
        assert(sigaction(SIGABRT, NULL, &currentAction) == 0);
        assert(!(currentAction.sa_flags & SA_SIGINFO) && currentAction.sa_handler == handleLateAbort);
        raise(SIGPIPE);
        raise(SIGILL);
        raise(SIGABRT);
        _exit(0);
    }

    if (scenario == PreserveLateHandlerOnOriginalChain) {
        struct sigaction pipeAction = { .sa_sigaction = forwardToSavedSignal, .sa_flags = SA_SIGINFO };
        sigemptyset(&pipeAction.sa_mask);
        assert(sigaction(SIGPIPE, &pipeAction, &savedSignal) == 0);
        raise(SIGPIPE);
        assert(sigaction(SIGPIPE, NULL, &pipeAction) == 0);
        assert((pipeAction.sa_flags & SA_SIGINFO) && pipeAction.sa_sigaction == forwardToSavedSignal);
        _exit(0);
    }

    if (scenario == EnabledTerm) {
        ftcrashcm_signal_sigterm_setMonitoringEnabled(true);
        struct sigaction termAction = { .sa_handler = handleTerm };
        sigemptyset(&termAction.sa_mask);
        assert(sigaction(SIGTERM, &termAction, NULL) == 0);
        reinstall();
        reinstall();
        raise(SIGTERM);
        _exit(0);
    }

    if (chainedPipe || scenario == PipeHandlerReturns || scenario == PipeHandlerReentry) {
        struct sigaction pipeAction = { 0 };
        sigemptyset(&pipeAction.sa_mask);
        if (scenario == DeferredPipeReentry || scenario == NestedPipeReentry) {
            pipeAction.sa_handler = restoreAndRedeliverSignal;
            pipeAction.sa_flags = scenario == NestedPipeReentry ? SA_NODEFER : 0;
        } else if (chainedPipe || scenario == PipeHandlerReentry) {
            pipeAction.sa_flags = SA_SIGINFO;
            pipeAction.sa_sigaction = scenario == ChainedPipeHandlerReentry
                ? forwardTwiceToSavedSignal : forwardToSavedSignal;
        } else {
            sigaddset(&pipeAction.sa_mask, SIGUSR1);
            pipeAction.sa_handler = handleOriginalPipe;
        }
        assert(sigaction(SIGPIPE, &pipeAction, &savedSignal) == 0);
        reinstall();

        int fds[2];
        assert(pipe(fds) == 0);
        close(fds[0]);
        const int writes = scenario == PipeHandlerReturns ? 2 : 1;
        for (int i = 0; i < writes; i++) {
            assert(write(fds[1], "x", 1) == -1 && errno == EPIPE);
            emit('R');
        }
        close(fds[1]);
        _exit(0);
    }

    if (scenario == InfoHandlerReturns || scenario == LegacyHandlerReturns) {
        struct sigaction action = { 0 };
        sigemptyset(&action.sa_mask);
        const int sig = scenario == InfoHandlerReturns ? SIGILL : SIGABRT;
        if (scenario == InfoHandlerReturns) {
            action.sa_flags = SA_SIGINFO;
            action.sa_sigaction = handleReturningIll;
        } else {
            action.sa_handler = handleLateAbort;
        }
        assert(sigaction(sig, &action, NULL) == 0);
        reinstall();

        assert(raise(sig) == 0);
        emit('R');
        assert(!signalAPI->isEnabled() && !exceptionAPI->isEnabled());
        _exit(0);
    }

    if (scenario == FaultAfterSecondReinstall) {
        struct sigaction firstAction = { .sa_handler = handleFirstSignal };
        sigemptyset(&firstAction.sa_mask);
        assert(sigaction(SIGBUS, &firstAction, NULL) == 0);
        assert(sigaction(SIGSEGV, &firstAction, NULL) == 0);
        reinstall();
    } else if (scenario == SignalReentryAfterSecondReinstall) {
        struct sigaction firstAction = { .sa_sigaction = handleFirstSignalInfo, .sa_flags = SA_SIGINFO };
        sigemptyset(&firstAction.sa_mask);
        assert(sigaction(SIGSEGV, &firstAction, NULL) == 0);
        reinstall();
    }

    foreignAction.sa_flags = SA_SIGINFO;
    sigemptyset(&foreignAction.sa_mask);
    if (scenario == SignalReentry || scenario == SignalReentryAfterSecondReinstall ||
        scenario == SignalWithoutReinstall) {
        foreignAction.sa_sigaction = scenario == SignalWithoutReinstall ? forwardToSavedSignal : handleForeignSignal;
        assert(sigaction(SIGSEGV, &foreignAction, &savedSignal) == 0);
        if (scenario != SignalWithoutReinstall) {
            reinstall();
            reinstall();
        }
        raise(SIGSEGV);
        _exit(11);
    }

    // Darwin can report a protection fault as either SIGBUS or SIGSEGV.
    foreignAction.sa_sigaction = handleForeignFault;
    assert(sigaction(SIGBUS, &foreignAction, NULL) == 0);
    assert(sigaction(SIGSEGV, &foreignAction, NULL) == 0);
    reinstall();
    reinstall();
    faultAddress = mmap(NULL, (size_t)getpagesize(), PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
    assert(faultAddress != MAP_FAILED);
    (void)*(volatile char *)faultAddress;
    _exit(13);
}

static bool expect(const char *name, Scenario scenario, const char *expectedOrder, int expectedSignal)
{
    int fds[2];
    assert(pipe(fds) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    if (pid == 0) {
        close(fds[0]);
        outFD = fds[1];
        runChild(scenario);
    }
    close(fds[1]);
    char order[16] = { 0 };
    size_t total = 0;
    char chunk[64];
    for (;;) {
        ssize_t count = read(fds[0], chunk, sizeof(chunk));
        if (count < 0 && errno == EINTR) {
            continue;
        }
        assert(count >= 0);
        if (count == 0) {
            break;
        }
        const size_t remaining = sizeof(order) - 1 - total;
        const size_t copy = (size_t)count < remaining ? (size_t)count : remaining;
        memcpy(order + total, chunk, copy);
        total += copy;
    }
    close(fds[0]);
    int status;
    assert(waitpid(pid, &status, 0) == pid);

    const bool isFault = scenario == Fault || scenario == FaultAfterSecondReinstall;
    const bool expectedExit = expectedSignal == 0
        ? WIFEXITED(status) && WEXITSTATUS(status) == 0
        : WIFSIGNALED(status) &&
          (WTERMSIG(status) == expectedSignal || (isFault && WTERMSIG(status) == SIGSEGV));
    if (!expectedExit || strcmp(order, expectedOrder) != 0) {
        fprintf(stderr, "%s: order=%s (expected %s), wait status=%d\n", name, order, expectedOrder, status);
        return false;
    }
    return true;
}

int main(void)
{
    bool passed = expect("original signal context", Fault, "FP", SIGBUS);
    passed &= expect("original signal context after a second reinstallation", FaultAfterSecondReinstall, "FP", SIGBUS);
    passed &= expect("unreported SIGTERM disables monitors and forwards the original signal", DisabledTerm, "THRHR", SIGSEGV);
    passed &= expect("unreported SIGTERM reentry exits by the original signal", DisabledTermReentry, "TH", SIGTERM);
    passed &= expect("deferred SIGTERM reentry after reinstallation ends by SIGTERM", DeferredTermReentry, "TH", SIGTERM);
    passed &= expect("SIGABRT during SIGTERM forwarding reaches the original handler", AbortDuringTermForwarding, "THA", SIGABRT);
    passed &= expect("SIGTERM shutdown restores original and reinstalled handlers", RestoreSignalsAfterTerm, "THRIPO", 0);
    passed &= expect("shutdown preserves a later handler on the original chain", PreserveLateHandlerOnOriginalChain, "PFI", 0);
    passed &= expect("monitored SIGTERM with a one-argument handler", EnabledTerm, "FH", 0);
    passed &= expect("closed pipe writes return EPIPE after SIGPIPE forwarding", PipeHandlerReturns, "FIRIR", 0);
    passed &= expect("SIGPIPE handler reentry exits by SIGPIPE", PipeHandlerReentry, "FP", SIGPIPE);
    passed &= expect("SIGPIPE reaches the initial host handler with original context and returns EPIPE",
                     ChainedPipeHandlerReturns, "FPIR", 0);
    passed &= expect("a second call to the initial SDK handler exits by SIGPIPE", ChainedPipeHandlerReentry, "FPIP", SIGPIPE);
    passed &= expect("deferred delivery to the initial SDK handler exits by SIGPIPE", DeferredPipeReentry, "FH", SIGPIPE);
    passed &= expect("nested kernel delivery to the initial SDK handler exits by SIGPIPE", NestedPipeReentry, "FH", SIGPIPE);
    passed &= expect("SIGILL handler receives the original context and returns", InfoHandlerReturns, "FIR", 0);
    passed &= expect("single-argument SIGABRT handler returns", LegacyHandlerReturns, "FOR", 0);
    passed &= expect("signal handler reentry exits by original signal", SignalReentry, "FP", SIGSEGV);
    passed &= expect("signal reentry after a second reinstallation", SignalReentryAfterSecondReinstall, "FP", SIGSEGV);
    passed &= expect("existing signal handler chain", SignalWithoutReinstall, "PFA", SIGSEGV);
    passed &= expect("exception handler reentry forwards once", ExceptionReentry, "FP", SIGABRT);
    passed &= expect("exception reentry after a second reinstallation", ExceptionAfterSecondReinstall, "FP", SIGABRT);
    passed &= expect("later exception handler without reinstallation", ExceptionWithoutReinstall, "PF", SIGABRT);
    if (passed) {
        puts("Crash handler reinstallation: repeated takeover, original context, SIGTERM and reentry checks passed");
    }
    return passed ? EXIT_SUCCESS : EXIT_FAILURE;
}
