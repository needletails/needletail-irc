import Dispatch
import NeedleTailAsyncSequence
import NeedleTailIRC

/// `IRCMessageGenerator` runs on the caller's executor; this one is a serial queue.
final class QueueExecutor: AnyExecutor {
    private let queue = DispatchQueue(label: "irc-benchmarks")
    let shouldExecuteAsTask = false

    func asUnownedTaskExecutor() -> UnownedTaskExecutor { UnownedTaskExecutor(ordinary: self) }
    func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(complexEquality: self) }
    func checkIsolated() { dispatchPrecondition(condition: .onQueue(queue)) }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
}
