//
//  FTCrashMonitor_Signal.c
//
//  Created by Karl Stenerud on 2012-01-28.
//
//  Copyright (c) 2012 Karl Stenerud. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall remain in place
// in this source code.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//

#include "FTEarlyCrash.h"
#include "FTCrashMonitor_Signal.h"

#include "FTCrashMonitorContext.h"
#include "FTCrashMonitorHelper.h"
#include "FTCrashMonitor_MachException.h"
#include "FTCrashID.h"
#include "FTCrashMachineContext.h"
#include "FTCrashSignalInfo.h"
#include "FTCrashStackCursor_MachineContext.h"
#include "FTSDKCompat.h"

#include "FTCrashLogger.h"

#if FT_HAS_SIGNAL

#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// ============================================================================
#pragma mark - Globals -
// ============================================================================

typedef void (*FTCrashSignalHandler)(int);
typedef void (*FTCrashSignalInfoHandler)(int, siginfo_t *, void *);

typedef enum {
    FTCrashSignalNotInstalled,
    FTCrashSignalInstalled,
    FTCrashSignalUninstalling,
    FTCrashSignalUninstalled,
    FTCrashSignalFailedInstall,
} FTCrashSignalInstallState;

typedef enum {
    FTCrashSignalNotReinstalled,
    FTCrashSignalInstallingWrapper,
    FTCrashSignalReinstalled,
} FTCrashSignalReinstallState;

// SDK flags do not add SA_NODEFER. Reinstall preserves it only when the displaced handler set it.
#if defined(__LP64__)
static const int signalContextFlags = SA_SIGINFO | SA_64REGSET;
#else
static const int signalContextFlags = SA_SIGINFO;
#endif

static struct {
    _Atomic(FTCrashSignalInstallState) installedState;
    atomic_bool isEnabled;
    atomic_bool sigtermMonitoringEnabled;
    atomic_bool handledSignals[NSIG];
    atomic_bool reinstalling;
    _Atomic(FTCrashSignalReinstallState) reinstallState[NSIG];

    // Each wrapper reads a callback with its own signature, even after a later installation changes it.
    struct {
        _Atomic(FTCrashSignalHandler) handler;
        _Atomic(FTCrashSignalInfoHandler) infoHandler;
        atomic_int flags;
        siginfo_t forwardedInfo;
    } replacedHandlers[NSIG];

#if FT_HAS_SIGNAL_STACK
    /** Our custom signal stack. The signal handler will use this as its stack. */
    stack_t signalStack;
#endif

    /** Signal handlers that were installed before we installed ours. */
    struct sigaction previousSignalHandlers[NSIG];

    FTCrash_ExceptionHandlerCallbacks callbacks;
} g_state;

static bool isEnabled(void) { return g_state.isEnabled && g_state.installedState == FTCrashSignalInstalled; }

// ============================================================================
#pragma mark - Private -
// ============================================================================

static bool uninstall(int redeliverSignal);
static void handleSignal(int sigNum, siginfo_t *signalInfo, void *userContext);
static void handleReinstalledSignal(int sigNum, siginfo_t *signalInfo, void *userContext);
static void handleReinstalledSignalInfo(int sigNum, siginfo_t *signalInfo, void *userContext);
static bool isSDKSignalHandler(const struct sigaction *action)
{
    return (action->sa_flags & SA_SIGINFO) &&
           (action->sa_sigaction == handleSignal || action->sa_sigaction == handleReinstalledSignal ||
            action->sa_sigaction == handleReinstalledSignalInfo);
}

static bool shouldWriteReport(int sigNum) { return !(sigNum == SIGTERM && !g_state.sigtermMonitoringEnabled); }

// ============================================================================
#pragma mark - Callbacks -
// ============================================================================

static void recordSignal(int sigNum, siginfo_t *signalInfo, void *userContext)
{
    const uint64_t eventTime = ft_earlyCrashNow();
    FTLOG_DEBUG("Trapped signal %d", sigNum);
    if (!isEnabled()) {
        return;
    }

    thread_t thisThread = (thread_t)ftcrashthread_self();
    FTCrash_MonitorContext *crashContext = g_state.callbacks.notify(
        thisThread, (FTCrash_ExceptionHandlingRequirements) { .asyncSafety = true,
                                                              .isFatal = true,
                                                              .shouldRecordAllThreads = true,
                                                              .shouldWriteReport = shouldWriteReport(sigNum) });
    crashContext->earlyCrashTime = eventTime;
    if (crashContext->requirements.shouldExitImmediately) {
        return;
    }

    FTLOG_DEBUG("Filling out context.");
    FTCrashStackCursor stackCursor = { 0 };
    FTCrashMachineContext machineContext = { 0 };
    ftcrashmc_getContextForSignal(userContext, &machineContext);
    ftcrashsc_initWithMachineContext(&stackCursor, FTCRASHSC_MAX_STACK_DEPTH, &machineContext);

    ftcrashcm_fillMonitorContext(crashContext, ftcrashcm_signal_getAPI());
    crashContext->offendingMachineContext = &machineContext;
    crashContext->registersAreValid = true;
    crashContext->faultAddress = (uintptr_t)signalInfo->si_addr;
    crashContext->signal.userContext = userContext;
    crashContext->signal.signum = signalInfo->si_signo;
    crashContext->signal.sigcode = signalInfo->si_code;
    crashContext->stackCursor = &stackCursor;

    g_state.callbacks.handle(crashContext);
}

static _Noreturn void terminateWithSignal(int sigNum)
{
    struct sigaction action = { .sa_handler = SIG_DFL };
    sigemptyset(&action.sa_mask);
    if (sigaction(sigNum, &action, NULL) == 0) {
        sigset_t signalSet;
        sigemptyset(&signalSet);
        sigaddset(&signalSet, sigNum);
        // Reentry must terminate even if the displaced callback never returns.
        pthread_sigmask(SIG_UNBLOCK, &signalSet, NULL);
        raise(sigNum);
    }
    _exit(128 + sigNum);
}

static bool restoreReinstalledHandler(int sigNum, struct sigaction *action)
{
    if (action->sa_sigaction == handleReinstalledSignalInfo) {
        action->sa_sigaction = atomic_load(&g_state.replacedHandlers[sigNum].infoHandler);
    } else if (action->sa_sigaction == handleReinstalledSignal) {
        action->sa_handler = atomic_load(&g_state.replacedHandlers[sigNum].handler);
    } else {
        return false;
    }
    // The wrapper kept the displaced handler's mask.
    action->sa_flags = atomic_load(&g_state.replacedHandlers[sigNum].flags);
    return sigaction(sigNum, action, NULL) == 0;
}

static bool beginSignalHandling(int sigNum, siginfo_t *signalInfo, bool reinstalled)
{
    // A displaced handler may restore our registration before calling its saved entry.
    // Only that callback receives this address. A fresh kernel delivery has its own siginfo.
    if (signalInfo == &g_state.replacedHandlers[sigNum].forwardedInfo) {
        if (atomic_load(&g_state.handledSignals[sigNum])) {
            terminateWithSignal(sigNum);
        }
        return false;
    }
    if (atomic_load(&g_state.installedState) != FTCrashSignalUninstalled) {
        const bool alreadyHandled = atomic_exchange(&g_state.handledSignals[sigNum], true);
        if (reinstalled && alreadyHandled) {
            terminateWithSignal(sigNum);
        }
        return !alreadyHandled;
    }

    if (reinstalled && atomic_load(&g_state.handledSignals[sigNum])) {
        terminateWithSignal(sigNum);
    }

    const bool unhandledWrapper = reinstalled && atomic_load(&g_state.reinstalling) &&
                                  !atomic_load(&g_state.handledSignals[sigNum]);
    struct sigaction current;
    if (sigaction(sigNum, NULL, &current) == 0 && isSDKSignalHandler(&current)) {
        // A late reinstall can become visible before its caller rolls it back.
        // Disarm it before forwarding this first delivery to the displaced handler.
        if (unhandledWrapper && restoreReinstalledHandler(sigNum, &current)) {
            return !atomic_exchange(&g_state.handledSignals[sigNum], true);
        }
        terminateWithSignal(sigNum);
    }
    return false;
}

static void forwardToHandler(int sigNum, siginfo_t *signalInfo, void *userContext,
                             FTCrashSignalHandler handler, FTCrashSignalInfoHandler infoHandler)
{
    if (infoHandler != NULL) {
        infoHandler(sigNum, signalInfo, userContext);
    } else {
        handler(sigNum);
    }
}

static void forwardToPreviousHandler(int sigNum, siginfo_t *signalInfo, void *userContext)
{
    // Continue the chain without replacing the current registration.
    const struct sigaction *previous = &g_state.previousSignalHandlers[sigNum];
    if (previous->sa_handler == SIG_DFL) {
        terminateWithSignal(sigNum);
    }
    if (previous->sa_handler == SIG_IGN) {
        return;
    }

    // Keep the caller's mask and apply the saved handler's mask. SA_NODEFER only controls
    // whether this helper adds sigNum; it does not remove a block already in the caller's mask.
    sigset_t callbackMask = previous->sa_mask;
    if (!(previous->sa_flags & SA_NODEFER)) {
        sigaddset(&callbackMask, sigNum);
    }
    sigset_t oldMask;
    const bool maskChanged = pthread_sigmask(SIG_BLOCK, &callbackMask, &oldMask) == 0;
    if (previous->sa_flags & SA_SIGINFO) {
        forwardToHandler(sigNum, signalInfo, userContext, NULL, previous->sa_sigaction);
    } else {
        forwardToHandler(sigNum, signalInfo, userContext, previous->sa_handler, NULL);
    }
    if (maskChanged) {
        pthread_sigmask(SIG_SETMASK, &oldMask, NULL);
    }
}

static void handleSignal(int sigNum, siginfo_t *signalInfo, void *userContext)
{
    if (atomic_load(&g_state.reinstallState[sigNum]) == FTCrashSignalNotReinstalled) {
        // Keep the original path when no handler was reinstalled: restore the saved actions and redeliver.
        recordSignal(sigNum, signalInfo, userContext);
        uninstall(0);
        raise(sigNum);
        return;
    }

    if (!beginSignalHandling(sigNum, signalInfo, false)) {
        return;
    }

    recordSignal(sigNum, signalInfo, userContext);
    if (uninstall(sigNum)) {
        raise(sigNum);
    } else {
        forwardToPreviousHandler(sigNum, signalInfo, userContext);
    }
}

static void recordAndForwardSignal(int sigNum, siginfo_t *signalInfo, void *userContext,
                                   FTCrashSignalHandler handler, FTCrashSignalInfoHandler infoHandler)
{
    if (!beginSignalHandling(sigNum, signalInfo, true)) {
        return;
    }

    recordSignal(sigNum, signalInfo, userContext);
    uninstall(0);
    if (handler != NULL || infoHandler != NULL) {
        // The kernel already applied the displaced handler's signal mask and flags.
        // Only the first delivery per signal reaches here. Keep its machine context intact.
        if (infoHandler != NULL) {
            g_state.replacedHandlers[sigNum].forwardedInfo = *signalInfo;
            signalInfo = &g_state.replacedHandlers[sigNum].forwardedInfo;
        }
        forwardToHandler(sigNum, signalInfo, userContext, handler, infoHandler);
    }
}

static void handleReinstalledSignal(int sigNum, siginfo_t *signalInfo, void *userContext)
{
    FTCrashSignalHandler handler = atomic_load(&g_state.replacedHandlers[sigNum].handler);
    recordAndForwardSignal(sigNum, signalInfo, userContext, handler, NULL);
}

static void handleReinstalledSignalInfo(int sigNum, siginfo_t *signalInfo, void *userContext)
{
    FTCrashSignalInfoHandler handler = atomic_load(&g_state.replacedHandlers[sigNum].infoHandler);
    recordAndForwardSignal(sigNum, signalInfo, userContext, NULL, handler);
}

// ============================================================================
#pragma mark - API -
// ============================================================================

static void install(void)
{
    FTCrashSignalInstallState expectedState = FTCrashSignalNotInstalled;
    if (!atomic_compare_exchange_strong(&g_state.installedState, &expectedState, FTCrashSignalInstalled)) {
        return;
    }
    FTLOG_DEBUG("Installing signal handler.");

#if FT_HAS_SIGNAL_STACK

    if (g_state.signalStack.ss_size == 0) {
        FTLOG_DEBUG("Allocating signal stack area.");
        g_state.signalStack.ss_size = SIGSTKSZ;
        g_state.signalStack.ss_sp = malloc(g_state.signalStack.ss_size);
    }

    FTLOG_DEBUG("Setting signal stack area.");
    if (sigaltstack(&g_state.signalStack, NULL) != 0) {
        FTLOG_ERROR("signalstack: %s", strerror(errno));
        goto failed;
    }
#endif

    const int *fatalSignals = ftcrashsignal_fatalSignals();
    int fatalSignalsCount = ftcrashsignal_numFatalSignals();

    struct sigaction action = { { 0 } };
    action.sa_flags = signalContextFlags | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    action.sa_sigaction = &handleSignal;

    for (int i = 0; i < fatalSignalsCount; i++) {
        const int sigNum = fatalSignals[i];
        struct sigaction *previous = &g_state.previousSignalHandlers[sigNum];
        if (sigaction(sigNum, NULL, previous) == 0) {
            // Installing a handler would turn an ignored signal into a reported crash.
            if (previous->sa_handler == SIG_IGN) {
                continue;
            }
            FTLOG_DEBUG("Assigning handler for signal %d", sigNum);
            if (sigaction(sigNum, &action, NULL) == 0) {
                continue;
            }
        }

        const int error = errno;
        char sigNameBuff[30];
        const char *sigName = ftcrashsignal_signalName(sigNum);
        if (sigName == NULL) {
            snprintf(sigNameBuff, sizeof(sigNameBuff), "%d", sigNum);
            sigName = sigNameBuff;
        }
        FTLOG_ERROR("sigaction (%s): %s", sigName, strerror(error));
        for (int j = i - 1; j >= 0; j--) {
            const int installedSignal = fatalSignals[j];
            const struct sigaction *original = &g_state.previousSignalHandlers[installedSignal];
            if (original->sa_handler != SIG_IGN) {
                sigaction(installedSignal, original, NULL);
            }
        }
        goto failed;
    }
    FTLOG_DEBUG("Signal handlers installed.");
    return;

failed:
    FTLOG_DEBUG("Failed to install signal handlers.");
    g_state.installedState = FTCrashSignalFailedInstall;
}

// The original handler can redeliver through the kernel if we restored its predecessor.
static bool uninstall(int redeliverSignal)
{
    FTCrashSignalInstallState expectedState = FTCrashSignalInstalled;
    if (!atomic_compare_exchange_strong(&g_state.installedState, &expectedState, FTCrashSignalUninstalling)) {
        return false;
    }
    FTLOG_DEBUG("Uninstalling signal handlers.");

    const int *fatalSignals = ftcrashsignal_fatalSignals();
    const int fatalSignalsCount = ftcrashsignal_numFatalSignals();
    bool canRedeliver = false;
    for (int i = 0; i < fatalSignalsCount; i++) {
        const int sigNum = fatalSignals[i];
        const struct sigaction *original = &g_state.previousSignalHandlers[sigNum];
        if (atomic_load(&g_state.reinstallState[sigNum]) == FTCrashSignalNotReinstalled) {
            // Initial install skipped SIG_IGN, so a later registration belongs to the host.
            if (original->sa_handler == SIG_IGN) {
                continue;
            }
        } else {
            // The kernel may already have installed a wrapper while sigaction is returning.
            struct sigaction action;
            if (sigaction(sigNum, NULL, &action) != 0 || !(action.sa_flags & SA_SIGINFO)) {
                continue;
            }
            if (action.sa_sigaction != handleSignal) {
                restoreReinstalledHandler(sigNum, &action);
                continue;
            }
        }
        const bool restored = sigaction(sigNum, original, NULL) == 0;
        if (sigNum == redeliverSignal) {
            canRedeliver = restored;
        }
    }

#if FT_HAS_SIGNAL_STACK
    g_state.signalStack = (stack_t) { 0 };
#endif
    atomic_store(&g_state.installedState, FTCrashSignalUninstalled);
    FTLOG_DEBUG("Signal handlers uninstalled.");
    return canRedeliver;
}

void ftcrashcm_signal_reinstallHandlers(void)
{
    if (!isEnabled() || atomic_exchange(&g_state.reinstalling, true)) {
        return;
    }
    const int *fatalSignals = ftcrashsignal_fatalSignals();
    const int fatalSignalsCount = ftcrashsignal_numFatalSignals();
    for (int i = 0; i < fatalSignalsCount && isEnabled(); i++) {
        const int sigNum = fatalSignals[i];
        if (sigNum == SIGPIPE || sigNum == SIGTERM) {
            continue;
        }
        struct sigaction current;
        if (sigaction(sigNum, NULL, &current) != 0 || current.sa_handler == SIG_DFL ||
            current.sa_handler == SIG_IGN) {
            continue;
        }

        if (isSDKSignalHandler(&current)) {
            continue;
        }

        const bool hasSignalInfo = (current.sa_flags & SA_SIGINFO) != 0;
        // Keep the other reporter's mask, stack and delivery flags, including SA_NODEFER if it set it.
        struct sigaction action = current;
        action.sa_flags |= signalContextFlags;
        // Publish the displaced handler before installing the wrapper. Restore the slots on failure.
        const FTCrashSignalReinstallState previousState =
            atomic_exchange(&g_state.reinstallState[sigNum], FTCrashSignalInstallingWrapper);
        if (!isEnabled()) {
            atomic_store(&g_state.reinstallState[sigNum], previousState);
            break;
        }
        const int previousFlags = atomic_exchange(&g_state.replacedHandlers[sigNum].flags, current.sa_flags);
        bool installed;
        if (hasSignalInfo) {
            action.sa_sigaction = handleReinstalledSignalInfo;
            FTCrashSignalInfoHandler previous = atomic_exchange(&g_state.replacedHandlers[sigNum].infoHandler,
                                                               current.sa_sigaction);
            installed = sigaction(sigNum, &action, NULL) == 0;
            if (!installed) {
                atomic_store(&g_state.replacedHandlers[sigNum].infoHandler, previous);
            }
        } else {
            action.sa_sigaction = handleReinstalledSignal;
            FTCrashSignalHandler previous = atomic_exchange(&g_state.replacedHandlers[sigNum].handler,
                                                           current.sa_handler);
            installed = sigaction(sigNum, &action, NULL) == 0;
            if (!installed) {
                atomic_store(&g_state.replacedHandlers[sigNum].handler, previous);
            }
        }
        if (!installed) {
            atomic_store(&g_state.replacedHandlers[sigNum].flags, previousFlags);
            atomic_store(&g_state.reinstallState[sigNum], previousState);
            continue;
        }
        atomic_store(&g_state.reinstallState[sigNum], FTCrashSignalReinstalled);
        if (!isEnabled()) {
            // Teardown may have passed this signal before our sigaction completed.
            if (sigaction(sigNum, NULL, &current) == 0 && (current.sa_flags & SA_SIGINFO) &&
                current.sa_sigaction == action.sa_sigaction) {
                restoreReinstalledHandler(sigNum, &current);
            }
            break;
        } else {
            const void *displaced = hasSignalInfo ? (const void *)current.sa_sigaction : (const void *)current.sa_handler;
            FTLOG_REINSTALLED_HANDLER(ftcrashsignal_signalName(sigNum), displaced,
                                      hasSignalInfo ? "handleReinstalledSignalInfo" : "handleReinstalledSignal");
        }
    }

    atomic_store(&g_state.reinstalling, false);
}

static const char *monitorId(void) { return "Signal"; }

static FTCrashMonitorFlag monitorFlags(void) { return FTCrashMonitorFlagAsyncSafe; }

static void setEnabled(bool enabled)
{
    bool expectedState = !enabled;
    if (!atomic_compare_exchange_strong(&g_state.isEnabled, &expectedState, enabled)) {
        // We were already in the expected state
        return;
    }

    if (enabled) {
        install();
    }
}

static void addContextualInfoToEvent(struct FTCrash_MonitorContext *eventContext)
{
    const char *machName = ftcrashcm_machexception_getAPI()->monitorId();

    if (!(strcmp(eventContext->monitorId, monitorId()) == 0 ||
          (machName && strcmp(eventContext->monitorId, machName) == 0))) {
        eventContext->signal.signum = SIGABRT;
    }
}

static void init(FTCrash_ExceptionHandlerCallbacks *callbacks) { g_state.callbacks = *callbacks; }

#endif /* FT_HAS_SIGNAL */

#if FT_HAS_SIGNAL
void ftcrashcm_signal_sigterm_setMonitoringEnabled(bool enabled) { g_state.sigtermMonitoringEnabled = enabled; }
#else
void ftcrashcm_signal_reinstallHandlers(void) {}
void ftcrashcm_signal_sigterm_setMonitoringEnabled(__unused bool enabled) {}
#endif

FTCrashMonitorAPI *ftcrashcm_signal_getAPI(void)
{
    static FTCrashMonitorAPI api = { 0 };
    if (ftcrashcma_initAPI(&api)) {
#if FT_HAS_SIGNAL
        api.init = init;
        api.monitorId = monitorId;
        api.monitorFlags = monitorFlags;
        api.setEnabled = setEnabled;
        api.isEnabled = isEnabled;
        api.addContextualInfoToEvent = addContextualInfoToEvent;
#endif
    }
    return &api;
}
