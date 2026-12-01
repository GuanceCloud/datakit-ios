//
//  CrashMonitorLoggingTests.m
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

#import "FTCrashLogger.h"
#import "FTCrashJSONCodec.h"
#import "FTInnerLog.h"
#import <os/log.h>
#include <assert.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdarg.h>
#include <string.h>

static unsigned logCreations;
static unsigned logWrites;
static unsigned handlerLookups;
static char handlerImage[128];
static char lastMessage[256];

os_log_t ft_testCreateCrashLog(const char *subsystem, const char *category)
{
    assert(strcmp(subsystem, "FTSDK") == 0);
    assert(strcmp(category, "CrashMonitor") == 0);
    ++logCreations;
    return OS_LOG_DEFAULT;
}

bool ft_testCrashLogTypeEnabled(os_log_t logger, os_log_type_t type)
{
    assert(logger == OS_LOG_DEFAULT && "Crash logger must be explicitly enabled");
    assert(type == OS_LOG_TYPE_ERROR || type == OS_LOG_TYPE_INFO || type == OS_LOG_TYPE_DEBUG);
    return true;
}

void ft_testWriteCrashLog(void *dso, os_log_t logger, os_log_type_t type,
                          const char *format, uint8_t *buffer, uint32_t size)
{
    (void)dso;
    (void)logger;
    (void)type;
    (void)format;
    (void)buffer;
    (void)size;
    ++logWrites;
}

int ft_testResolveCrashHandler(const void *address, Dl_info *info)
{
    ++handlerLookups;
    errno = EINVAL;
    if (address == handlerImage) {
        return 0;
    }
    info->dli_fname = "/path/to/CrashReporter.framework/CrashReporter";
    info->dli_fbase = handlerImage;
    info->dli_sname = address == handlerImage + 0x40 ? "thirdPartyHandler" : NULL;
    return 1;
}

int ft_testFormatCrashLog(char *buffer, size_t size, const char *format, va_list args)
{
    int length = vsnprintf(buffer, size, format, args);
    snprintf(lastMessage, sizeof(lastMessage), "%s", buffer);
    return length;
}

int ft_testFormatCrashHandlerLog(char *buffer, size_t size, const char *format, ...)
{
    va_list args;
    va_start(args, format);
    int length = ft_testFormatCrashLog(buffer, size, format, args);
    va_end(args);
    return length;
}

static int discardEncodedJSON(__unused const char *data, __unused int length, __unused void *userData)
{
    return FTCRASHJSON_OK;
}

int main(void)
{
    @autoreleasepool {
        FTLOG_ERROR("Default-off probe");
        assert(logCreations == 0 && logWrites == 0);
        assert(![FTLog isSwizzleLogEnabled] && ![FTLog isLoggerEnabled]);

        [FTLog enableCrashMonitorLog:YES];
        FTLOG_ERROR("Enabled probe");
        assert(logCreations == 1 && logWrites == 1);
        assert(![FTLog isSwizzleLogEnabled] && ![FTLog isLoggerEnabled]);

        [FTLog enableSwizzleLog:YES];
        [FTLog enableCrashMonitorLog:NO];
        FTLOG_ERROR("Disabled probe with Swizzle enabled");
        assert(logCreations == 1 && logWrites == 1);
        assert([FTLog isSwizzleLogEnabled] && ![FTLog isLoggerEnabled]);

        [FTLog enableCrashMonitorLog:YES];
        [FTLog enableSwizzleLog:NO];
        FTLOG_ERROR("Re-enabled probe");
        assert(logCreations == 1 && logWrites == 2);

        [FTLog enableCrashMonitorLog:NO];
        [FTLog enableLog:YES];
        FTLOG_ERROR("Disabled probe");
        assert(logCreations == 1 && logWrites == 2);
        assert(![FTLog isSwizzleLogEnabled] && [FTLog isLoggerEnabled]);

        FTLOG_REINSTALLED_HANDLER("SIGSEGV", handlerImage + 0x40, "handleReinstalledSignalInfo");
        assert(handlerLookups == 0 && logWrites == 2);

        [FTLog enableCrashMonitorLog:YES];
        errno = EPIPE;
        FTLOG_REINSTALLED_HANDLER("SIGSEGV", handlerImage + 0x40, "handleReinstalledSignalInfo");
        assert(handlerLookups == 1 && logWrites == 3 && errno == EPIPE);
        assert(strcmp(lastMessage, "Reinstalled SIGSEGV: replaced CrashReporter+0x40 (nearest=thirdPartyHandler), installed handleReinstalledSignalInfo") == 0);

        FTLOG_REINSTALLED_HANDLER("NSUncaughtException", handlerImage + 0x60, "handleReinstalledException");
        assert(handlerLookups == 2 && logWrites == 4);
        assert(strcmp(lastMessage, "Reinstalled NSUncaughtException: replaced CrashReporter+0x60 (nearest=unavailable), installed handleReinstalledException") == 0);

        FTLOG_REINSTALLED_HANDLER("SIGABRT", handlerImage, "handleReinstalledSignal");
        assert(handlerLookups == 3 && logWrites == 5);
        assert(strcmp(lastMessage, "Reinstalled SIGABRT: replaced handler image unavailable, installed handleReinstalledSignal") == 0);

        FTCrashJSONEncodeContext encoder;
        ftcrashjson_beginEncode(&encoder, false, discardEncodedJSON, NULL);
        assert(ftcrashjson_beginObject(&encoder, NULL) == FTCRASHJSON_OK);
        const char *reason = "synthetic-exception-payload\x01";
        assert(ftcrashjson_addStringElement(&encoder, "reason", reason, FTCRASHJSON_SIZE_AUTOMATIC) ==
               FTCRASHJSON_ERROR_INVALID_CHARACTER);
        assert(logWrites == 6);
        assert(strstr(lastMessage, "synthetic-exception-payload") == NULL);
        assert(strcmp(lastMessage, "Invalid character 0x01 in JSON string") == 0);
        [FTLog enableCrashMonitorLog:NO];
    }
    puts("Crash Monitor logging: opt-in, toggle, independence, handler identity and JSON privacy checks passed");
    return 0;
}
