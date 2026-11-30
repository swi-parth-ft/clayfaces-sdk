import Foundation

nonisolated enum StudioRenderError: LocalizedError {
    case missingModel, ended, render(String)
    var errorDescription: String? {
        switch self {
        case .missingModel: "Clayfaces could not find the bundled Luma model or its renderer."
        case .ended: "The avatar renderer stopped. Try rendering again."
        case let .render(message): message
        }
    }
}
