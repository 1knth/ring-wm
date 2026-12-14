#import "RNInternal.h"

// _SLPSSetFrontProcessWithOptions modes (yabai: kCPSUserGenerated, kCPSNoWindows).
static const uint32_t kFrontWithWindow = 0x200;
static const uint32_t kFrontWithoutRaise = 0x400;

pid_t rn_front_process(void)
{
    const RNFunctions *f = rn_fn();
    if (!f->_SLPSGetFrontProcess || !f->GetProcessPID) return 0;
    ProcessSerialNumber psn = {0, 0};
    if (f->_SLPSGetFrontProcess(&psn) != noErr) return 0;
    pid_t pid = 0;
    if (f->GetProcessPID(&psn, &pid) != noErr) return 0;
    return pid > 0 ? pid : 0;
}

// yabai window_manager_make_key_window: two event records, 0x01 then 0x02, naming the window.
static void post_key_window_records(ProcessSerialNumber *psn, uint32_t windowID)
{
    const RNFunctions *f = rn_fn();
    uint8_t bytes[0xf8] = {0};
    bytes[0x04] = 0xf8;
    bytes[0x3a] = 0x10;
    memcpy(bytes + 0x3c, &windowID, sizeof(uint32_t));
    memset(bytes + 0x20, 0xff, 0x10);
    bytes[0x08] = 0x01;
    f->SLPSPostEventRecordTo(psn, bytes);
    bytes[0x08] = 0x02;
    f->SLPSPostEventRecordTo(psn, bytes);
}

// A 0x0d record telling the process a window gained (0x01) or lost (0x02) key status.
static void post_key_change_record(ProcessSerialNumber *psn, uint32_t windowID, uint8_t change)
{
    uint8_t bytes[0xf8] = {0};
    bytes[0x04] = 0xf8;
    bytes[0x08] = 0x0d;
    bytes[0x8a] = change;
    memcpy(bytes + 0x3c, &windowID, sizeof(uint32_t));
    rn_fn()->SLPSPostEventRecordTo(psn, bytes);
}

static RNStatus prepare(pid_t pid, uint32_t windowID, ProcessSerialNumber *psn)
{
    if (pid <= 0 || !windowID) return RNStatusInvalidArgument;
    if (!rn_capabilities().focus) return RNStatusUnavailable;
    if (!rn_psn_for_pid(pid, psn)) return RNStatusNotFound;
    // A window id that is not the process's own would make some other window key.
    const RNFunctions *f = rn_fn();
    int32_t owner = 0;
    if (f->SLSGetWindowOwner && f->SLSGetWindowOwner(rn_main_connection(), windowID, &owner) == kCGErrorSuccess && owner) {
        pid_t ownerPid = rn_connection_pid(owner);
        if (ownerPid && ownerPid != pid) return RNStatusInvalidArgument;
    }
    return RNStatusSuccess;
}

RNStatus rn_focus_window(pid_t pid, uint32_t windowID)
{
    ProcessSerialNumber psn;
    RNStatus status = prepare(pid, windowID, &psn);
    if (status != RNStatusSuccess) return status;
    if (rn_fn()->_SLPSSetFrontProcessWithOptions(&psn, windowID, kFrontWithWindow) != kCGErrorSuccess) return RNStatusFailed;
    post_key_window_records(&psn, windowID);
    return RNStatusSuccess;
}

RNStatus rn_focus_window_without_raise(pid_t pid, uint32_t windowID, uint32_t previousKeyWindowID)
{
    ProcessSerialNumber psn;
    RNStatus status = prepare(pid, windowID, &psn);
    if (status != RNStatusSuccess) return status;
    const RNFunctions *f = rn_fn();

    // yabai window_manager_focus_window_without_raise: within the front process, tell the old key window it
    // lost key status and the new one it gained it. Some apps are confused if the two arrive together.
    ProcessSerialNumber front = {0, 0};
    if (previousKeyWindowID && previousKeyWindowID != windowID && f->_SLPSGetFrontProcess(&front) == noErr
        && front.highLongOfPSN == psn.highLongOfPSN && front.lowLongOfPSN == psn.lowLongOfPSN) {
        post_key_change_record(&psn, previousKeyWindowID, 0x02);
        usleep(10000);
        post_key_change_record(&psn, windowID, 0x01);
    }

    if (f->_SLPSSetFrontProcessWithOptions(&psn, windowID, kFrontWithoutRaise) != kCGErrorSuccess) return RNStatusFailed;
    post_key_window_records(&psn, windowID);
    return RNStatusSuccess;
}

RNStatus rn_post_active(pid_t pid, uint32_t windowID, bool active)
{
    ProcessSerialNumber psn;
    RNStatus status = prepare(pid, windowID, &psn);
    if (status != RNStatusSuccess) return status;
    post_key_change_record(&psn, windowID, active ? 0x01 : 0x02);
    // An app that is active still gives the click that makes a window key to nothing but that, where the
    // view under it says so (Chromium's page). So the window is made key first, in this order.
    if (active) post_key_window_records(&psn, windowID);
    return RNStatusSuccess;
}

RNStatus rn_event_set_window(CGEventRef event, uint32_t windowID, CGPoint point)
{
    if (!event || !windowID) return RNStatusInvalidArgument;
    if (!rn_fn()->CGEventSetWindowLocation) return RNStatusUnavailable;
    CGEventSetIntegerValueField(event, (CGEventField)51, windowID);
    rn_fn()->CGEventSetWindowLocation(event, point);
    return RNStatusSuccess;
}

CGPoint rn_cursor_location(void)
{
    CGEventRef event = CGEventCreate(NULL);
    if (!event) return CGPointZero;
    CGPoint point = CGEventGetLocation(event);
    CFRelease(event);
    return point;
}

RNStatus rn_warp_cursor(CGPoint point)
{
    if (!isfinite(point.x) || !isfinite(point.y)) return RNStatusInvalidArgument;
    if (CGWarpMouseCursorPosition(point) != kCGErrorSuccess) return RNStatusFailed;
    // A warp holds back real mouse movement for a moment; reattaching the mouse ends that.
    CGAssociateMouseAndMouseCursorPosition(true);
    return RNStatusSuccess;
}
