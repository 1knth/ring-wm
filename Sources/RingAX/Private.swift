import ApplicationServices
import Foundation

// The two private Accessibility functions this package needs. Both have been in HIServices for many releases,
// need no entitlement and work with System Integrity Protection on.

/// The WindowServer id of the window an element is. A message to the app, like any other Accessibility call.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Makes an element from the token an app uses to name one of its elements to other processes.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

/// Elements by remote token.
///
/// An AppKit app numbers the elements it has handed out, and the token of one is 20 bytes: the pid, a zero, the
/// tag 'coco', and the number. An element made from a token answers like the original, wherever its window is, so
/// trying every number reaches windows on Spaces that are not on screen, which the app's window list leaves out.
/// Only elements the app has handed to some Accessibility client before have a number: a window nobody has ever
/// asked about is not found this way.
enum RemoteToken {
    static let length = 20
    private static let cocoaTag: Int32 = 0x636f_636f

    static func data(pid: pid_t, elementID: UInt64) -> Data {
        var data = Data(count: length)
        data.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: Int32(pid), toByteOffset: 0, as: Int32.self)
            bytes.storeBytes(of: Int32(0), toByteOffset: 4, as: Int32.self)
            bytes.storeBytes(of: cocoaTag, toByteOffset: 8, as: Int32.self)
            bytes.storeBytes(of: elementID, toByteOffset: 12, as: UInt64.self)
        }
        return data
    }

    static func element(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        _AXUIElementCreateWithRemoteToken(data(pid: pid, elementID: elementID) as CFData)?.takeRetainedValue()
    }
}
