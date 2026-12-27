#ifndef OMH_STARTUP_READINESS_H
#define OMH_STARTUP_READINESS_H
#include <stdbool.h>

/* Dispatch-time gate. A document retry cannot start a guest or a service. */
static inline bool OMHCanLoadLocalDocument(bool hasURL, bool guestReady, bool serviceReady) {
    return hasURL && guestReady && serviceReady;
}

/* Receipt for the initial local document, never interactive workspace readiness. */
static inline bool OMHStartupDocumentOK(long status, bool localOrigin, bool html,
                                         bool canDisplay, bool attachment) {
    return status == 200 && localOrigin && html && canDisplay && !attachment;
}

typedef enum {
    OMHStartupFinishIgnore,
    OMHStartupFinishInvalid,
    OMHStartupFinishDocument
} OMHStartupFinish;

static inline OMHStartupFinish OMHStartupFinishReceipt(bool currentNavigation, bool committed,
        bool guestReady, bool serviceReady, bool currentEntryURL) {
    if (!currentNavigation) return OMHStartupFinishIgnore;
    return committed && guestReady && serviceReady && currentEntryURL
        ? OMHStartupFinishDocument : OMHStartupFinishInvalid;
}

typedef enum {
    OMHPageFailureIgnore,
    OMHPageFailureStartup,
    OMHPageFailureVisible
} OMHPageFailure;

static inline OMHPageFailure OMHPageFailureReceipt(bool currentStartup, bool currentVisible, bool cancelled) {
    if (currentStartup) return OMHPageFailureStartup;
    return currentVisible && !cancelled ? OMHPageFailureVisible : OMHPageFailureIgnore;
}
typedef enum {
    OMHStartupRetryIgnore,
    OMHStartupRetryDocument,
    OMHStartupRetryService
} OMHStartupRetry;

/* Only an explicit tap on a current visible failure can request recovery. */
static inline OMHStartupRetry OMHStartupRetryReceipt(bool documentFailure, bool visibleFailure,
        bool guestReady, bool serviceReady, bool currentPort, bool serviceFailedOrStopped) {
    if (!visibleFailure || !guestReady) return OMHStartupRetryIgnore;
    if (documentFailure)
        return serviceReady && currentPort && !serviceFailedOrStopped
            ? OMHStartupRetryDocument : OMHStartupRetryIgnore;
    return !serviceReady && serviceFailedOrStopped ? OMHStartupRetryService : OMHStartupRetryIgnore;
}
#endif
