import Foundation

struct AccountDocuments: Decodable, Sendable {
    struct Article: Decodable, Sendable {
        struct Section: Decodable, Sendable {
            let title: String
            let anchor: String?
            let paragraphs: [String]
        }
        let title: String
        let date: String
        let version: String
        let sections: [Section]
    }

    let privacy: Article
    let terms: Article

    static let bundled: AccountDocuments? = {
        guard let url = Bundle.main.url(forResource: "CurbWatchLegal", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AccountDocuments.self, from: data)
    }()
}
