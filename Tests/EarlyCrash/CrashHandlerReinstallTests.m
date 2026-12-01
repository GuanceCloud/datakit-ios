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
#include <setjmp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ucontext.h>
#include <sys/wait.h>
#include <unistd.h>

uint64_t ft_earlyCrashNow(void) { return 0; }

static bool captureReinstallations;
static struct {
    const char *monitor;
    const void *displaced;
    const char *installed;
} reinstallations[4];
static size_t reinstallationCount;

void ft_asyncLogC(int levelType, __unused const char *level, __unused const char *file,
                  __unused const char *function, __unused int line, const char *fmt, ...)
{
    if (captureReinstallations && levelType == FT_LOG_LEVEL_INFO && fmt == NULL) {
        assert(reinstallationCount < sizeof(reinstallations) / sizeof(reinstallations[0]));
        va_list args;
        va_start(args, fmt);
        reinstallations[reinstallationCount].monitor = va_arg(args, const char *);
        reinstallations[reinstallationCount].displaced = va_arg(args, const void *);
        reinstallations[reinstallationCount].installed = va_arg(args, const char *);
        va_end(args);
        ++reinstallationCount;
    }
}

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

static volatile sig_atomic_t sendTermAfterIllRegistration;

int ft_test_sigaction(int sig, const struct sigaction *action, struct sigaction *previous)
{
    int result = sigaction(sig, action, previous);
    if (result == 0 && sendTermAfterIllRegistration && sig == SIGILL && action != NULL) {
        sendTermAfterIllRegistration = 0;
        // The kernel has installed the wrapper, but the reinstalling caller has not resumed.
        assert(raise(SIGTERM) == 0);
    }
    return result;
}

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

static void forwardToSavedSignalAndMark(int sig, siginfo_t *info, void *context)
{
    emit('P');
    savedSignal.sa_sigaction(sig, info, context);
    emit('Q');
}

static void handleFirstSignal(int sig)
{
    emit('A');
    struct sigaction action = { .sa_handler = SIG_DFL };
    sigemptyset(&action.sa_mask);
    sigaction(sig, &action, NULL);
    raise(sig);
}

static void handleReturningFirstSignal(__unused int sig)
{
    emit('A');
}

static void handleFirstSignalInfo(int sig, __unused siginfo_t *info, __unused void *context)
{
    handleFirstSignal(sig);
}

static void handleFirstException(__unused NSException *exception) { emit('A'); }

static void reenterOriginalExceptionHandlerOnce(NSException *exception)
{
    static unsigned calls;
    emit(exception == originalException ? 'A' : 'X');
    if (++calls == 1) {
        savedException(exception);
    }
}

static void handleForeignException(NSException *exception)
{
    emit(exception == originalException ? 'P' : 'X');
    if (savedException != NULL) {
        savedException(exception);
    }
}

static void handleTerm(__unused int sig) { emit('H'); }
static void handleInitialTerm(__unused int sig) { emit('A'); }
static void handleReturningTerm(__unused int sig) { emit('I'); }
static void handleOriginalSignal(__unused int sig)
{
    sigset_t mask;
    bool maskPreserved = pthread_sigmask(SIG_BLOCK, NULL, &mask) == 0 && sigismember(&mask, SIGUSR1) == 1;
    emit(maskPreserved ? 'I' : 'X');
}
static bool calledChainedPipeHandler;
static bool callSavedPipeHandlerTwice;
static bool jumpFromPipeHandler;
static volatile sig_atomic_t recoveredFromPipe;
static sigjmp_buf pipeRecovery;

static void handleChainedPipe(int sig, siginfo_t *info, void *context)
{
    const bool firstCall = !calledChainedPipeHandler;
    calledChainedPipeHandler = true;
    forwardToSavedSignal(sig, info, context);
    if (firstCall && (sig != SIGPIPE || info->si_signo != SIGPIPE || info->si_code != originalSignalCode ||
                      context == NULL || context != originalContext)) {
        emit('X');
    }
    if (callSavedPipeHandlerTwice) {
        forwardToSavedSignal(sig, info, context);
    }
    if (jumpFromPipeHandler && !recoveredFromPipe) {
        recoveredFromPipe = 1;
        siglongjmp(pipeRecovery, 1);
    }
}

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

    if (termHandlerReenters) {
        savedSignal.sa_sigaction(sig, info, context);
    }
    const bool validSignal = sig == SIGTERM && info->si_signo == SIGTERM && context != NULL;
    const bool validContext = !termHandlerReenters || (info->si_code == originalSignalCode && context == originalContext);
    const bool validMonitoring = signalAPI->isEnabled() != termHandlerReenters &&
        exceptionAPI->isEnabled() != termHandlerReenters;
    emit(validSignal && validContext && validMonitoring ? 'H' : 'X');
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
    TermWithDefaultPredecessor,
    AbortDuringTermForwarding,
    RestoreSignalsAfterTerm,
    TermDuringIllReinstall,
    RestorePipeAfterIll,
    LegacyPipeRedelivery,
    EnabledTerm,
    ReturningTerm,
    ReportedReturningTerm,
    IgnoredPipe,
    IgnoredPipeWithLateHandler,
    PipeHandlerReturns,
    PipeWithDefaultPredecessor,
    PipeCallbackWithDefaultPredecessor,
    PipeCallback,
    RepeatedPipeCallback,
    PipeCallbackThenLongJump,
    InfoHandlerReturns,
    LegacyHandlerReturns,
    SignalCallback,
    SignalCallbackAfterSecondReinstall,
    SignalWithoutReinstall,
    SignalWithoutReinstallReturningHandlers,
    ExceptionReentry,
    ExceptionAfterSecondReinstall,
    ExceptionWithoutReinstall,
    NestedExceptionWithoutReinstall,
    ReinstallDiagnostics,
} Scenario;

static void runChild(Scenario scenario)
{
    alarm(5);
    FTCrash_ExceptionHandlerCallbacks callbacks = { .notify = notifyException, .handle = recordCrash };
    exceptionAPI = ftcrashcm_nsexception_getAPI();
    signalAPI = ftcrashcm_signal_getAPI();
    exceptionAPI->init(&callbacks);
    signalAPI->init(&callbacks);
    if (scenario == NestedExceptionWithoutReinstall) {
        NSSetUncaughtExceptionHandler(reenterOriginalExceptionHandlerOnce);
        exceptionAPI->setEnabled(true);
        savedException = NSGetUncaughtExceptionHandler();
        @autoreleasepool {
            originalException = [NSException exceptionWithName:@"Test" reason:@"Nested original handler" userInfo:nil];
            @throw originalException;
        }
    }
    reinstall(); // Crash collection has not started yet.
    exceptionAPI->setEnabled(true);
    if (scenario == SignalWithoutReinstall || scenario == SignalWithoutReinstallReturningHandlers) {
        struct sigaction firstAction = { .sa_handler = scenario == SignalWithoutReinstall
                                                           ? handleFirstSignal
                                                           : handleReturningFirstSignal };
        sigemptyset(&firstAction.sa_mask);
        assert(sigaction(SIGSEGV, &firstAction, NULL) == 0);
    }
    if (scenario == AbortDuringTermForwarding) {
        struct sigaction abortAction = { .sa_handler = handleFirstSignal };
        sigemptyset(&abortAction.sa_mask);
        assert(sigaction(SIGABRT, &abortAction, NULL) == 0);
    }
    if (scenario == DisabledTerm || scenario == DisabledTermReentry ||
        scenario == TermWithDefaultPredecessor || scenario == AbortDuringTermForwarding ||
        scenario == RestoreSignalsAfterTerm || scenario == EnabledTerm ||
        scenario == IgnoredPipeWithLateHandler || scenario == TermDuringIllReinstall) {
        struct sigaction termAction = { .sa_handler = SIG_DFL };
        sigemptyset(&termAction.sa_mask);
        if (scenario == DisabledTermReentry) {
            termAction.sa_handler = handleInitialTerm;
        } else if (scenario == AbortDuringTermForwarding) {
            termAction.sa_handler = abortFromTermHandler;
        } else if (scenario == RestoreSignalsAfterTerm || scenario == EnabledTerm ||
                   scenario == IgnoredPipeWithLateHandler || scenario == TermDuringIllReinstall) {
            termAction.sa_handler = handleTerm;
        }
        assert(sigaction(SIGTERM, &termAction, NULL) == 0);
    }
    const bool pipeCallback = scenario == PipeCallback || scenario == RepeatedPipeCallback ||
        scenario == PipeCallbackThenLongJump;
    const bool returningTerm = scenario == ReturningTerm || scenario == ReportedReturningTerm;
    if (returningTerm) {
        struct sigaction termAction = { .sa_handler = handleReturningTerm };
        sigemptyset(&termAction.sa_mask);
        assert(sigaction(SIGTERM, &termAction, &savedSignal) == 0);
    }
    if (pipeCallback || scenario == PipeHandlerReturns ||
        scenario == RestoreSignalsAfterTerm || scenario == LegacyPipeRedelivery || scenario == RestorePipeAfterIll) {
        struct sigaction pipeAction = { .sa_handler = handleOriginalSignal };
        sigemptyset(&pipeAction.sa_mask);
        sigaddset(&pipeAction.sa_mask, SIGUSR1);
        assert(sigaction(SIGPIPE, &pipeAction, NULL) == 0);
    }
    const bool ignoresPipeAtInstall = scenario == IgnoredPipe || scenario == IgnoredPipeWithLateHandler;
    const bool defaultPipeAtInstall = scenario == PipeWithDefaultPredecessor || scenario == PipeCallbackWithDefaultPredecessor;
    if (ignoresPipeAtInstall || defaultPipeAtInstall) {
        struct sigaction action = { .sa_handler = ignoresPipeAtInstall ? SIG_IGN : SIG_DFL };
        sigemptyset(&action.sa_mask);
        assert(sigaction(SIGPIPE, &action, NULL) == 0);
    }
    if (scenario == ReportedReturningTerm) {
        ftcrashcm_signal_sigterm_setMonitoringEnabled(true);
    }
    signalAPI->setEnabled(true);

    if (returningTerm) {
        reinstall();
        struct sigaction installed;
        struct sigaction current;
        assert(sigaction(SIGTERM, NULL, &installed) == 0);
        reinstall();
        assert(sigaction(SIGTERM, NULL, &current) == 0);
        assert(current.sa_sigaction == installed.sa_sigaction && current.sa_flags == installed.sa_flags);
        assert(raise(SIGTERM) == 0);
        emit('R');
        assert(sigaction(SIGTERM, NULL, &current) == 0);
        assert(current.sa_handler == handleReturningTerm);
        _exit(0);
    }

    if (ignoresPipeAtInstall) {
        assert(raise(SIGPIPE) == 0);
        emit('R');

        reinstall();
        struct sigaction action;
        assert(sigaction(SIGPIPE, NULL, &action) == 0);
        assert(action.sa_handler == SIG_IGN);
        int fds[2];
        assert(pipe(fds) == 0);
        close(fds[0]);
        assert(write(fds[1], "x", 1) == -1 && errno == EPIPE);
        close(fds[1]);
        emit('R');

        assert(signalAPI->isEnabled());
        if (scenario == IgnoredPipeWithLateHandler) {
            struct sigaction lateAction = { .sa_handler = handleOriginalSignal };
            sigemptyset(&lateAction.sa_mask);
            sigaddset(&lateAction.sa_mask, SIGUSR1);
            assert(sigaction(SIGPIPE, &lateAction, NULL) == 0);
            reinstall();
            assert(raise(SIGPIPE) == 0);
            assert(raise(SIGTERM) == 0);
            assert(sigaction(SIGPIPE, NULL, &action) == 0);
            assert(action.sa_handler == handleOriginalSignal && sigismember(&action.sa_mask, SIGUSR1) == 1);
            assert(raise(SIGPIPE) == 0);
        }
        _exit(0);
    }

    if (scenario == PipeWithDefaultPredecessor || scenario == TermWithDefaultPredecessor) {
        raise(scenario == PipeWithDefaultPredecessor ? SIGPIPE : SIGTERM);
        _exit(23);
    }

    if (scenario == ReinstallDiagnostics) {
        captureReinstallations = true;
        reinstall();
        assert(reinstallationCount == 0);

        NSSetUncaughtExceptionHandler(handleFirstException);
        struct sigaction action = { .sa_handler = handleTerm };
        sigemptyset(&action.sa_mask);
        assert(sigaction(SIGSEGV, &action, NULL) == 0);
        reinstall();
        assert(reinstallationCount == 2);
        reinstall();
        assert(reinstallationCount == 2);

        NSSetUncaughtExceptionHandler(handleForeignException);
        action.sa_sigaction = handleFirstSignalInfo;
        action.sa_flags = SA_SIGINFO;
        assert(sigaction(SIGSEGV, &action, NULL) == 0);
        reinstall();
        assert(reinstallationCount == 4);

        assert(strcmp(reinstallations[0].monitor, "NSUncaughtException") == 0);
        assert(reinstallations[0].displaced == (const void *)handleFirstException);
        assert(strcmp(reinstallations[0].installed, "handleReinstalledException") == 0);
        assert(strcmp(reinstallations[1].monitor, "SIGSEGV") == 0);
        assert(reinstallations[1].displaced == (const void *)handleTerm);
        assert(strcmp(reinstallations[1].installed, "handleReinstalledSignal") == 0);
        assert(strcmp(reinstallations[2].monitor, "NSUncaughtException") == 0);
        assert(reinstallations[2].displaced == (const void *)handleForeignException);
        assert(strcmp(reinstallations[2].installed, "handleReinstalledException") == 0);
        assert(strcmp(reinstallations[3].monitor, "SIGSEGV") == 0);
        assert(reinstallations[3].displaced == (const void *)handleFirstSignalInfo);
        assert(strcmp(reinstallations[3].installed, "handleReinstalledSignalInfo") == 0);
        _exit(0);
    }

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
        struct sigaction current;
        assert(sigaction(SIGTERM, NULL, &current) == 0);
        emit(current.sa_sigaction == termAction.sa_sigaction && current.sa_flags == termAction.sa_flags ? 'K' : 'X');
        assert(raise(SIGTERM) == 0);
        emit('R');

        assert(sigaction(SIGTERM, NULL, &current) == 0);
        if (termHandlerReenters) {
            assert(!(current.sa_flags & SA_SIGINFO) && current.sa_handler == handleInitialTerm);
        } else {
            assert(current.sa_flags == termAction.sa_flags && current.sa_sigaction == termAction.sa_sigaction);
            assert(sigismember(&current.sa_mask, SIGUSR1) == 1);
        }
        assert(raise(SIGTERM) == 0);
        emit('R');
        if (termHandlerReenters) {
            // The process remains alive with Crash monitoring disabled.
            raise(SIGSEGV);
            _exit(10);
        }
        _exit(0);
    }

    if (scenario == AbortDuringTermForwarding) {
        raise(SIGTERM);
        _exit(15);
    }

    if (scenario == RestoreSignalsAfterTerm) {
        struct sigaction illAction = { .sa_sigaction = forwardToSavedSignal, .sa_flags = SA_SIGINFO | SA_RESTART };
        sigemptyset(&illAction.sa_mask);
        sigaddset(&illAction.sa_mask, SIGUSR1);
        assert(sigaction(SIGILL, &illAction, &savedSignal) == 0);
        assert(sigaction(SIGILL, NULL, &illAction) == 0);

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
        assert(!(currentAction.sa_flags & SA_SIGINFO) && currentAction.sa_handler == handleOriginalSignal);
        assert(sigaction(SIGILL, NULL, &currentAction) == 0);
        assert(currentAction.sa_flags == illAction.sa_flags && currentAction.sa_sigaction == forwardToSavedSignal);
        assert(sigismember(&currentAction.sa_mask, SIGUSR1) == 1);
        assert(sigaction(SIGABRT, NULL, &currentAction) == 0);
        assert(!(currentAction.sa_flags & SA_SIGINFO) && currentAction.sa_handler == handleLateAbort);
        raise(SIGPIPE);
        raise(SIGILL);
        raise(SIGABRT);
        _exit(0);
    }

    if (scenario == TermDuringIllReinstall || scenario == RestorePipeAfterIll) {
        struct sigaction ill = { .sa_handler = handleReturningFirstSignal };
        sigemptyset(&ill.sa_mask);
        assert(sigaction(SIGILL, &ill, NULL) == 0);
        sendTermAfterIllRegistration = scenario == TermDuringIllReinstall;
        reinstall();
        struct sigaction current;
        if (scenario == TermDuringIllReinstall) {
            assert(!sendTermAfterIllRegistration);
            assert(sigaction(SIGILL, NULL, &current) == 0);
            assert(current.sa_handler == handleReturningFirstSignal);
            assert(raise(SIGILL) == 0);
        } else {
            struct sigaction latePipe = { .sa_sigaction = forwardToSavedSignal, .sa_flags = SA_SIGINFO };
            sigemptyset(&latePipe.sa_mask);
            assert(sigaction(SIGPIPE, &latePipe, &savedSignal) == 0);
            assert(raise(SIGILL) == 0);
            assert(sigaction(SIGPIPE, NULL, &current) == 0);
            assert(current.sa_handler == handleOriginalSignal);
            assert(raise(SIGPIPE) == 0);
        }
        _exit(0);
    }

    if (scenario == LegacyPipeRedelivery) {
        struct sigaction pipeAction = { .sa_sigaction = forwardToSavedSignalAndMark, .sa_flags = SA_SIGINFO };
        sigemptyset(&pipeAction.sa_mask);
        assert(sigaction(SIGPIPE, &pipeAction, &savedSignal) == 0);
        raise(SIGPIPE);
        emit('R');
        _exit(0);
    }

    if (scenario == EnabledTerm) {
        ftcrashcm_signal_sigterm_setMonitoringEnabled(true);
        reinstall();
        reinstall();
        raise(SIGTERM);
        _exit(0);
    }

    const bool latePipeCallback = pipeCallback || scenario == PipeCallbackWithDefaultPredecessor;
    if (latePipeCallback || scenario == PipeHandlerReturns) {
        callSavedPipeHandlerTwice = scenario == RepeatedPipeCallback;
        jumpFromPipeHandler = scenario == PipeCallbackThenLongJump;
        struct sigaction lateAction = {
            .sa_sigaction = handleChainedPipe,
            .sa_flags = SA_SIGINFO
        };
        sigemptyset(&lateAction.sa_mask);
        if (latePipeCallback) {
            assert(sigaction(SIGPIPE, &lateAction, &savedSignal) == 0);
            assert(sigaction(SIGPIPE, NULL, &lateAction) == 0);
        }
        reinstall();
        if (latePipeCallback) {
            struct sigaction current;
            assert(sigaction(SIGPIPE, NULL, &current) == 0);
            emit(current.sa_sigaction == lateAction.sa_sigaction && current.sa_flags == lateAction.sa_flags ? 'K' : 'X');
        }

        int fds[2];
        assert(pipe(fds) == 0);
        close(fds[0]);
        if (jumpFromPipeHandler) {
            if (sigsetjmp(pipeRecovery, 1) != 0) {
                emit('J');
            }
        }
        const int writes = jumpFromPipeHandler ? 1 : 2;
        for (int i = 0; i < writes; i++) {
            assert(write(fds[1], "x", 1) == -1 && errno == EPIPE);
            emit('R');
        }
        close(fds[1]);
        struct sigaction current;
        assert(sigaction(SIGPIPE, NULL, &current) == 0);
        if (latePipeCallback) {
            assert(!(current.sa_flags & SA_SIGINFO) && current.sa_handler == handleOriginalSignal);
            assert(sigismember(&current.sa_mask, SIGUSR1) == 1);
        } else {
            assert(!(current.sa_flags & SA_SIGINFO) && current.sa_handler == handleOriginalSignal);
            assert(sigismember(&current.sa_mask, SIGUSR1) == 1);
        }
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
    } else if (scenario == SignalCallbackAfterSecondReinstall) {
        struct sigaction firstAction = { .sa_sigaction = handleFirstSignalInfo, .sa_flags = SA_SIGINFO };
        sigemptyset(&firstAction.sa_mask);
        assert(sigaction(SIGSEGV, &firstAction, NULL) == 0);
        reinstall();
    }

    foreignAction.sa_flags = SA_SIGINFO;
    sigemptyset(&foreignAction.sa_mask);
    if (scenario == SignalCallback || scenario == SignalCallbackAfterSecondReinstall ||
        scenario == SignalWithoutReinstall || scenario == SignalWithoutReinstallReturningHandlers) {
        foreignAction.sa_sigaction = scenario == SignalWithoutReinstallReturningHandlers
                                         ? forwardToSavedSignalAndMark
                                         : forwardToSavedSignal;
        assert(sigaction(SIGSEGV, &foreignAction, &savedSignal) == 0);
        if (scenario != SignalWithoutReinstall && scenario != SignalWithoutReinstallReturningHandlers) {
            reinstall();
            reinstall();
        }
        raise(SIGSEGV);
        emit('R');
        _exit(0);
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
    passed &= expect("reinstallation leaves a non-forwarding SIGTERM handler in control",
                     DisabledTerm, "KHRHR", 0);
    passed &= expect("SIGTERM without its own reinstall restores and redelivers to the initial handler",
                     DisabledTermReentry, "KTHARAR", SIGSEGV);
    passed &= expect("an SDK-owned SIGTERM restores a saved default disposition without a report",
                     TermWithDefaultPredecessor, "T", SIGTERM);
    passed &= expect("SIGABRT during SIGTERM forwarding reaches the original handler", AbortDuringTermForwarding, "THA", SIGABRT);
    passed &= expect("SIGTERM shutdown restores handlers and later SIGILL callbacks bypass Guance",
                     RestoreSignalsAfterTerm, "THRIPO", 0);
    passed &= expect("without reinstallation, SIGPIPE restores the original handler and redelivers",
                     LegacyPipeRedelivery, "PFQIR", 0);
    passed &= expect("SIGPIPE ignored before installation produces no report", IgnoredPipe, "RR", 0);
    passed &= expect("a later handler for a previously ignored SIGPIPE stays in control",
                     IgnoredPipeWithLateHandler, "RRITHI", 0);
    passed &= expect("SIGILL teardown restores the initial SIGPIPE handler", RestorePipeAfterIll, "FAI", 0);
    passed &= expect("SIGTERM during SIGILL reinstall restores the displaced handler", TermDuringIllReinstall, "THA", 0);
    passed &= expect("SIGTERM reinstall leaves the SDK handler in control", ReturningTerm, "TIR", 0);
    passed &= expect("reported SIGTERM restores its returning original handler", ReportedReturningTerm, "FIR", 0);
    passed &= expect("monitored SIGTERM with a one-argument handler", EnabledTerm, "FH", 0);
    passed &= expect("an SDK-owned SIGPIPE restores the original handler and returns EPIPE",
                     PipeHandlerReturns, "FIRIR", 0);
    passed &= expect("an SDK-owned SIGPIPE restores a saved default disposition",
                     PipeWithDefaultPredecessor, "F", SIGPIPE);
    passed &= expect("a later SIGPIPE handler forwards to the saved default disposition",
                     PipeCallbackWithDefaultPredecessor, "KPF", SIGPIPE);
    passed &= expect("two closed-pipe writes return EPIPE when the third party calls the saved SDK entry",
                     PipeCallback, "KPFIRIR", 0);
    passed &= expect("repeated saved SDK callbacks follow the original SIGPIPE redelivery path",
                     RepeatedPipeCallback, "KPFPIRIR", 0);
    passed &= expect("a closed-pipe write after siglongjmp returns EPIPE",
                     PipeCallbackThenLongJump, "KPFIJIR", 0);
    passed &= expect("SIGILL handler receives the original context and returns", InfoHandlerReturns, "FIR", 0);
    passed &= expect("single-argument SIGABRT handler returns", LegacyHandlerReturns, "FOR", 0);
    passed &= expect("a saved SDK callback after reinstall breaks the return cycle through the system",
                     SignalCallback, "FP", SIGSEGV);
    passed &= expect("a saved reinstalled SDK callback breaks the return cycle through the system",
                     SignalCallbackAfterSecondReinstall, "FP", SIGSEGV);
    passed &= expect("existing signal handler chain", SignalWithoutReinstall, "PFA", SIGSEGV);
    passed &= expect("without reinstallation, a returning predecessor receives kernel redelivery",
                     SignalWithoutReinstallReturningHandlers, "PFQAR", 0);
    passed &= expect("exception handler reentry forwards once", ExceptionReentry, "FP", SIGABRT);
    passed &= expect("exception reentry after a second reinstallation", ExceptionAfterSecondReinstall, "FP", SIGABRT);
    passed &= expect("later exception handler without reinstallation", ExceptionWithoutReinstall, "PF", SIGABRT);
    passed &= expect("original exception handler forwards a nested callback without reinstallation",
                     NestedExceptionWithoutReinstall, "FAA", SIGABRT);
    passed &= expect("reinstallation identifies displaced handlers and skips unchanged registrations", ReinstallDiagnostics, "", 0);
    if (passed) {
        puts("Crash handler reinstallation: repeated takeover, original context, SIGTERM and reentry checks passed");
    }
    return passed ? EXIT_SUCCESS : EXIT_FAILURE;
}
