import Darwin
import Foundation

public protocol ChildProcessWatching: Sendable {
    func watch(service: ServiceDefinition, pidState: RuntimePidState, runner: ManagedProcessRunner)
}

public final class AppChildReaper: ChildProcessWatching, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.nocoo.loft.child.reaper", qos: .utility)
    private let lock = NSLock()
    private var activeSources: [Int32: DispatchSourceProcess] = [:]
    private let onUnexpectedExit: (@Sendable (ServiceDefinition, Int32) -> Void)?

    public init(onUnexpectedExit: (@Sendable (ServiceDefinition, Int32) -> Void)? = nil) {
        self.onUnexpectedExit = onUnexpectedExit
    }

    public func watch(service: ServiceDefinition, pidState: RuntimePidState, runner: ManagedProcessRunner) {
        guard let pid = pidState.pid, pid > 0 else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        registerSource(source, for: pid)

        source.setEventHandler { [weak self] in
            guard let self, let src = self.consumeSource(for: pid) else { return }
            src.cancel()
            self.reapAndClear(service: service, pid: pid, generation: pidState.generation, runner: runner)
        }
        source.resume()

        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            let res = waitpid(pid, &status, WNOHANG)
            if res == pid || (res == -1 && errno == ECHILD) {
                guard let src = self.consumeSource(for: pid) else { return }
                src.cancel()
                self.reapWithStatus(
                    service: service,
                    reapedPID: res,
                    status: status,
                    generation: pidState.generation,
                    runner: runner
                )
            }
        }
    }

    private func registerSource(_ source: DispatchSourceProcess, for pid: Int32) {
        lock.lock()
        let previous = activeSources.updateValue(source, forKey: pid)
        lock.unlock()
        previous?.cancel()
    }

    private func consumeSource(for pid: Int32) -> DispatchSourceProcess? {
        lock.lock()
        let src = activeSources.removeValue(forKey: pid)
        lock.unlock()
        return src
    }

    private func reapAndClear(service: ServiceDefinition, pid: Int32, generation: Int, runner: ManagedProcessRunner) {
        var status: Int32 = 0
        let reaped = waitpid(pid, &status, WNOHANG)
        reapWithStatus(service: service, reapedPID: reaped, status: status, generation: generation, runner: runner)
    }

    private func reapWithStatus(
        service: ServiceDefinition,
        reapedPID: Int32,
        status: Int32,
        generation: Int,
        runner: ManagedProcessRunner
    ) {
        let outcome = (try? runner.clearPidStateOutcomeIfGenerationMatches(
            serviceId: service.id,
            generation: generation
        )) ?? PidClearOutcome(cleared: false, wasStopping: false)
        guard outcome.cleared, !outcome.wasStopping else { return }
        let signalBits = status & 0x7F
        let exitCode = (status >> 8) & 0xFF
        let abnormal = reapedPID > 0 && (signalBits != 0 || exitCode != 0)
        if abnormal {
            onUnexpectedExit?(service, status)
        }
    }
}
