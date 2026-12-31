import Darwin
import Foundation

/// Coding a generation package nests more frames than a cooperative or dispatch thread holds: about 512 KB, partly used by the caller.
/// Work that needs more moves to a thread of its own while the caller waits. That thread takes nothing from the cooperative
/// pool, so waiting for it cannot block the pool. It carries no task: only for work that reads no task-local value,
/// checks no cancellation and takes no lock its caller holds.
enum RoomyStack {
    static let size = 8 << 20
    static let required = 2 << 20

    /// Bytes left below the current frame.
    static var remaining: Int {
        let thread = pthread_self()
        var marker: UInt8 = 0
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let used = withUnsafeMutablePointer(to: &marker) { top - UInt(bitPattern: $0) }
        return Int(pthread_get_stacksize_np(thread)) - Int(used)
    }

    /// Runs in place where the stack is large enough, as on the main thread.
    static func run<Value>(_ body: () throws -> Value) throws -> Value {
        guard remaining < required else { return try body() }
        return try withoutActuallyEscaping(body) { body in
            var result: Result<Value, any Error>?
            let work = Work { result = Result(catching: body) }
            guard work.finishOnOwnThread() else { return try body() }
            guard let result else { preconditionFailure("The thread ended without a result.") }
            return try result.get()
        }
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try run { try JSONDecoder().decode(type, from: data) }
    }

    private final class Work {
        private let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }

        /// False when the system gives no thread; the work has not run then.
        func finishOnOwnThread() -> Bool {
            var attributes = pthread_attr_t()
            guard pthread_attr_init(&attributes) == 0 else { return false }
            defer { pthread_attr_destroy(&attributes) }
            guard pthread_attr_setstacksize(&attributes, RoomyStack.size) == 0 else { return false }
            pthread_attr_set_qos_class_np(&attributes, qos_class_self(), 0)
            var thread: pthread_t?
            let started = withExtendedLifetime(self) {
                pthread_create(&thread, &attributes, { context in
                    autoreleasepool { Unmanaged<Work>.fromOpaque(context).takeUnretainedValue().body() }
                    return nil
                }, Unmanaged.passUnretained(self).toOpaque())
            }
            guard started == 0, let thread else { return false }
            let joined = withExtendedLifetime(self) { pthread_join(thread, nil) }
            precondition(joined == 0, "The thread could not be joined.")
            return true
        }
    }
}
