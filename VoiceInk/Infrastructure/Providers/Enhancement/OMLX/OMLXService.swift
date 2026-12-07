import Foundation
import LLMkit

/// Settings and model list of a local oMLX server. Chat requests use the OpenAI-compatible path in `AIService`.
enum OMLXService {
    static let defaultBaseURL = "http://localhost:8000"
    /// The OpenAI client refuses an empty key; oMLX ignores the key when its check is switched off.
    static let placeholderKey = "omlx"

    private static let baseURLKey = "omlxBaseURL"
    private static let modelsKey = "omlxModels"

    private struct ModelList: Decodable {
        struct Model: Decodable {
            let id: String
            let model_type: String?
        }
        let data: [Model]
    }

    static var baseURL: String {
        get { UserDefaults.standard.string(forKey: baseURLKey) ?? defaultBaseURL }
        set { UserDefaults.standard.set(ReoLogic.serverRoot(newValue) ?? defaultBaseURL, forKey: baseURLKey) }
    }

    /// Kept between launches, so the modes work before the server has answered.
    static var models: [String] {
        UserDefaults.standard.stringArray(forKey: modelsKey) ?? []
    }

    static func refreshModels() async throws -> [String] {
        guard let url = URL(string: baseURL + "/v1/models") else { throw LLMKitError.invalidURL(baseURL) }
        let key = APIKeyManager.shared.getAPIKey(forProvider: AIProvider.omlx.rawValue) ?? placeholderKey
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw LLMKitError.httpError(statusCode: status, message: String(decoding: data, as: UTF8.self))
        }
        // The server also lists embedding and audio models, which cannot correct text.
        let models = try JSONDecoder().decode(ModelList.self, from: data).data
            .filter { ["llm", "vlm"].contains($0.model_type ?? "llm") }
            .map(\.id)
        UserDefaults.standard.set(models, forKey: modelsKey)
        return models
    }
}
