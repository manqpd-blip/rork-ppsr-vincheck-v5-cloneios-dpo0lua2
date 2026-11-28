import Foundation

/// Runs the Pay Advantage suite and reports progress as it goes.
///
/// The checks run one at a time, in cost order — everything free first, then
/// the read-only calls, then the ones that send cards, then the ones that move
/// money. A result appears the moment its check finishes rather than at the
/// end, so a long live run is something you can watch rather than wait out.
@MainActor
@Observable
final class PayAdvantageTestSuiteRunner {
    private(set) var results: [PayAdvantageCheckResult] = []
    private(set) var isRunning = false
    /// The check being run right now.
    private(set) var currentTitle: String?
    private(set) var completedCount = 0
    private(set) var plannedCount = 0
    private(set) var report: PayAdvantageSuiteReport?

    /// Which groups this run will cover. Everything that cannot cost anything
    /// is on to start with; the two that talk to real cards are opt-in.
    var selectedGroups: Set<PayAdvantageSuiteGroup> = PayAdvantageSuiteGroup.safeByDefault

    private var task: Task<Void, Never>?

    var progress: Double {
        guard plannedCount > 0 else { return 0 }
        return min(1, Double(completedCount) / Double(plannedCount))
    }

    /// True when the run will send something to a real gateway.
    var willTouchTheNetwork: Bool {
        selectedGroups.contains { $0.needsNetwork }
    }

    /// True when the run will actually move money.
    var willMoveMoney: Bool {
        selectedGroups.contains { $0.movesMoney }
    }

    func toggle(_ group: PayAdvantageSuiteGroup) {
        if selectedGroups.contains(group) {
            selectedGroups.remove(group)
        } else {
            selectedGroups.insert(group)
        }
    }

    func results(in group: PayAdvantageSuiteGroup) -> [PayAdvantageCheckResult] {
        results.filter { $0.check.group == group }
    }

    // MARK: - Running

    func start() {
        guard !isRunning else { return }
        task?.cancel()

        let host = PayAdvantageStore.baseURL
        let customer = PayAdvantageStore.customerCode
        let context = PayAdvantageSuiteContext(
            service: PayAdvantageService(
                baseURLString: host,
                credentials: PayAdvantageStore.credentials,
                customerCode: customer
            ),
            baseURL: host,
            customerCode: customer
        )

        results = []
        report = nil
        completedCount = 0
        isRunning = true
        let startedAt = Date()

        let offline = selectedGroups.contains(.reading) ? PayAdvantageReadingChecks.all() : []
        var live: [LiveCheck] = []
        if selectedGroups.contains(.requests) { live += PayAdvantageRequestChecks.all() }
        if selectedGroups.contains(.connection) { live += PayAdvantageLiveChecks.connection() }
        if selectedGroups.contains(.cards) { live += PayAdvantageLiveChecks.cards() }
        if selectedGroups.contains(.money) { live += PayAdvantageLiveChecks.money() }
        plannedCount = offline.count + live.count

        task = Task { [weak self] in
            guard let self else { return }

            for item in offline {
                if Task.isCancelled { break }
                self.currentTitle = item.check.title
                let began = Date()
                var proof = CheckProof()
                item.run(&proof)
                self.append(
                    PayAdvantageCheckResult(
                        check: item.check,
                        state: proof.state,
                        evidence: proof.evidence,
                        duration: Date().timeIntervalSince(began)
                    )
                )
            }

            // A setup that cannot work makes every later live check a slow way
            // of learning the same thing twice, so the rest is skipped with the
            // reason attached rather than run into the ground.
            var blockedReason: String?

            for item in live {
                if Task.isCancelled { break }
                self.currentTitle = item.check.title
                let began = Date()

                if let blockedReason, item.check.group == .cards || item.check.group == .money {
                    self.append(
                        PayAdvantageCheckResult(
                            check: item.check,
                            state: .skipped(blockedReason),
                            evidence: [],
                            duration: 0
                        )
                    )
                    continue
                }

                let proof = await item.run(context)
                let result = PayAdvantageCheckResult(
                    check: item.check,
                    state: proof.state,
                    evidence: proof.evidence,
                    duration: Date().timeIntervalSince(began)
                )
                self.append(result)

                if item.check.id == "connection.customer", case .failed(let reason) = result.state {
                    blockedReason = "The setup was not usable: \(reason)"
                }
            }

            self.finish(startedAt: startedAt, host: host, customer: customer)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        currentTitle = nil
    }

    private func append(_ result: PayAdvantageCheckResult) {
        results.append(result)
        completedCount += 1
    }

    private func finish(startedAt: Date, host: String, customer: String) {
        report = PayAdvantageSuiteReport(
            results: results,
            startedAt: startedAt,
            finishedAt: Date(),
            host: PayAdvantageStore.hostLabel(host),
            customerCode: customer
        )
        isRunning = false
        currentTitle = nil
        task = nil
    }
}
