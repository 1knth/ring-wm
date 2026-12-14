#import "RNInternal.h"

// How long one message to the app may take before it counts as not responding.
static const float kMessagingTimeout = 0.25f;
// The remote token: pid, zero, the tag 'coco', then the element number.
static const int32_t kCocoaTokenTag = 0x636f636f;
static const uint64_t kLastElementNumber = 0x7fff;

static RNStatus status_for_ax_error(AXError error)
{
    switch (error) {
    case kAXErrorSuccess: return RNStatusSuccess;
    case kAXErrorCannotComplete: return RNStatusAppNotResponding;
    case kAXErrorInvalidUIElement: return RNStatusNotFound;
    case kAXErrorIllegalArgument: return RNStatusInvalidArgument;
    default: return RNStatusFailed;
    }
}

RNStatus rn_ax_window_id(AXUIElementRef element, uint32_t *windowID)
{
    if (!windowID) return RNStatusInvalidArgument;
    *windowID = 0;
    if (!element) return RNStatusInvalidArgument;
    const RNFunctions *f = rn_fn();
    if (!f->_AXUIElementGetWindow) return RNStatusUnavailable;
    uint32_t wid = 0;
    AXError error = f->_AXUIElementGetWindow(element, &wid);
    if (error == kAXErrorSuccess && !wid) return RNStatusNotFound;
    if (error == kAXErrorSuccess) *windowID = wid;
    return status_for_ax_error(error);
}

static bool append(RNAXWindowList *list, size_t *capacity, AXUIElementRef element, uint32_t windowID)
{
    if (list->count == *capacity) {
        size_t grown = *capacity ? *capacity * 2 : 8;
        RNAXWindow *windows = realloc(list->windows, grown * sizeof(RNAXWindow));
        if (!windows) return false;
        list->windows = windows;
        *capacity = grown;
    }
    list->windows[list->count++] = (RNAXWindow){(AXUIElementRef)CFRetain(element), windowID};
    return true;
}

RNStatus rn_ax_copy_windows_by_token(pid_t pid, const uint32_t *wanted, size_t wantedCount, double timeoutSeconds,
                                     RNAXWindowList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNAXWindowList){0};
    if (pid <= 0 || (wantedCount && !wanted)) return RNStatusInvalidArgument;
    const RNFunctions *f = rn_fn();
    if (!f->_AXUIElementCreateWithRemoteToken || !f->_AXUIElementGetWindow) return RNStatusUnavailable;
    if (wanted && wantedCount == 0) return RNStatusSuccess;

    CFMutableDataRef token = CFDataCreateMutable(kCFAllocatorDefault, 20);
    bool *found = wanted ? calloc(wantedCount, sizeof(bool)) : NULL;
    if (!token || (wanted && !found)) {
        if (token) CFRelease(token);
        free(found);
        return RNStatusNoMemory;
    }
    CFDataSetLength(token, 20);
    uint8_t *bytes = CFDataGetMutableBytePtr(token);
    int32_t pid32 = pid;
    int32_t zero = 0;
    memcpy(bytes, &pid32, sizeof pid32);
    memcpy(bytes + 4, &zero, sizeof zero);
    memcpy(bytes + 8, &kCocoaTokenTag, sizeof kCocoaTokenTag);

    size_t remaining = wantedCount;
    size_t capacity = 0;
    double deadline = timeoutSeconds > 0 ? rn_now() + timeoutSeconds : INFINITY;
    RNStatus status = RNStatusSuccess;

    for (uint64_t number = 0; number <= kLastElementNumber; number++) {
        double now = rn_now();
        if (now >= deadline) {
            status = RNStatusTimedOut;
            break;
        }
        memcpy(bytes + 12, &number, sizeof number);
        AXUIElementRef element = f->_AXUIElementCreateWithRemoteToken(token);
        if (!element) continue;
        float timeout = kMessagingTimeout;
        if (deadline - now < timeout) timeout = (float)(deadline - now);
        AXUIElementSetMessagingTimeout(element, timeout > 0.001f ? timeout : 0.001f);

        CFTypeRef role = NULL;
        double sent = rn_now();
        AXError error = AXUIElementCopyAttributeValue(element, kAXRoleAttribute, &role);
        // An unknown number answers at once; only a message that ran out its whole timeout means a hung app.
        if (error == kAXErrorCannotComplete && rn_now() - sent >= timeout * 0.9) {
            CFRelease(element);
            status = rn_now() >= deadline ? RNStatusTimedOut : RNStatusAppNotResponding;
            break;
        }
        bool isWindow = error == kAXErrorSuccess && role && CFGetTypeID(role) == CFStringGetTypeID()
            && CFEqual(role, kAXWindowRole);
        if (role) CFRelease(role);

        uint32_t wid = 0;
        if (isWindow && f->_AXUIElementGetWindow(element, &wid) == kAXErrorSuccess && wid) {
            bool keep = true;
            for (size_t i = 0; i < out->count && keep; i++) keep = out->windows[i].windowID != wid;
            if (keep && wanted) {
                keep = false;
                for (size_t i = 0; i < wantedCount; i++) {
                    if (wanted[i] == wid && !found[i]) {
                        found[i] = true;
                        remaining--;
                        keep = true;
                    }
                }
            }
            if (keep && !append(out, &capacity, element, wid)) {
                CFRelease(element);
                status = RNStatusNoMemory;
                break;
            }
        }
        CFRelease(element);
        if (wanted && remaining == 0) break;
    }

    CFRelease(token);
    free(found);
    if (status == RNStatusNoMemory) rn_ax_window_list_free(out);
    return status;
}

void rn_ax_window_list_free(RNAXWindowList *list)
{
    if (!list) return;
    for (size_t i = 0; i < list->count; i++) CFRelease(list->windows[i].element);
    free(list->windows);
    *list = (RNAXWindowList){0};
}
