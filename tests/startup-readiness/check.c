/* Offline only: cc -std=c99 -Wall -Wextra -Werror tests/startup-readiness/check.c -o /tmp/omh-readiness && /tmp/omh-readiness */
#include "../../app/OMHStartupReadiness.h"
#include <stdio.h>

int main(void) {
    const long statuses[] = {0, 200, 204, 206, 302, 304, 401, 404, 500, 503};
    unsigned n = 0;
    for (unsigned i = 0; i < sizeof statuses / sizeof statuses[0]; i++) {
        for (unsigned m = 0; m < 16; m++, n++) {
            if (OMHStartupDocumentOK(statuses[i], m & 1, m & 2, m & 4, m & 8)
                != (statuses[i] == 200 && m == 7)) return 1;
        }
    }
    for (unsigned m = 0; m < 32; m++, n++) {
        OMHStartupFinish expect = !(m & 1) ? OMHStartupFinishIgnore
            : m == 31 ? OMHStartupFinishDocument : OMHStartupFinishInvalid;
        if (OMHStartupFinishReceipt(m & 1, m & 2, m & 4, m & 8, m & 16) != expect) return 2;
    }
    for (unsigned m = 0; m < 8; m++, n++) {
        OMHPageFailure expect = (m & 1) ? OMHPageFailureStartup
            : m == 2 ? OMHPageFailureVisible : OMHPageFailureIgnore;
        if (OMHPageFailureReceipt(m & 1, m & 2, m & 4) != expect) return 3;
    }
    for (unsigned m = 0; m < 64; m++, n++) {
        OMHStartupRetry expect = OMHStartupRetryIgnore;
        switch (m) {
            case 31: expect = OMHStartupRetryDocument; break;
            case 38: case 54: expect = OMHStartupRetryService; break;
            default: break;
        }
        if (OMHStartupRetryReceipt(m & 1, m & 2, m & 4, m & 8, m & 16, m & 32) != expect)
            return 4;
    }
    /* The user tapped Retry on a live document failure. Readiness may differ at dispatch. */
    if (OMHStartupRetryReceipt(true, true, true, true, true, false) != OMHStartupRetryDocument)
        return 5;
    for (unsigned m = 0; m < 8; m++, n++) {
        if (OMHCanLoadLocalDocument(m & 1, m & 2, m & 4) != (m == 7)) return 6;
    }
    printf("%u readiness, failure and explicit Retry predicate cases passed\n", n);
    return 0;
}
