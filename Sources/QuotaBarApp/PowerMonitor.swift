import Foundation
import IOKit.ps

/// Native power-source change notifications (AC/battery and Low Power Mode).
/// No polling: the run-loop source fires only when macOS reports a change.
final class PowerMonitor {
    private var source: CFRunLoopSource?
    var onChange: (() -> Void)?

    init() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.onChange?()
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?
            .takeRetainedValue() {
            self.source = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    deinit {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }
}
