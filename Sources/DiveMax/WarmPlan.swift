import Foundation

extension AgentRun {
    /// The provisional readers never receive a Surface, an instruction to
    /// perform input, or each other's answers. Each one must match its own
    /// final query before the regular run can consume its stream.
    @MainActor final class WarmPlan {
        let goal: String
        let since = Stopwatch()
        let preview: PlanPreview
        let worker: Task<String, Error>
        let review: Task<String, Error>?
        private let scene: Scene
        private let route: ModelOptions?
        private var pending: [AgentQuery.Purpose: AgentQuery]

        init(goal: String, scene: Scene, model: AgentModel, plan: AgentQuery, criteria: AgentQuery?) {
            self.goal = goal
            self.scene = scene
            route = (model as? HTTPPlanner)?.options
            pending = [.plan: plan]
            pending[.criteria] = criteria
            let output = PlanPreview()
            preview = output
            worker = Task {
                try Task.checkCancellation()
                return try await model.generate(plan) { output.receive($0) }
            }
            review = criteria.map { question in
                Task {
                    try Task.checkCancellation()
                    return try await model.generate(question) { _ in }
                }
            }
        }

        func take(_ request: AgentQuery, scene current: Scene, model: AgentModel) -> Task<String, Error>? {
            guard let possible = pending.removeValue(forKey: request.purpose),
                let task = request.purpose == .plan ? worker : review
            else { return nil }
            guard !task.isCancelled, since.ms < 3500, route == (model as? HTTPPlanner)?.options,
                scene.sameEvidence(as: current), possible == request
            else {
                task.cancel()
                if request.purpose == .plan { preview.discard() }
                return nil
            }
            return task
        }

        // A typed command or an early refusal can bypass the agent loop
        // after the draft has left SpeechPreparation.
        deinit {
            worker.cancel()
            review?.cancel()
        }

        func cancel() {
            preview.discard()
            pending.removeAll()
            worker.cancel()
            review?.cancel()
        }
    }
}
