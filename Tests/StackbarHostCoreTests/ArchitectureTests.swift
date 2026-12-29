import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import StackbarHostCore
import StackbarProtocol

@Suite("Architecture Ports & Canonical Parsers")
struct ArchitectureTests {
    @Test("PluginReadme parses description, multiline facts, highlights, FAQ, and release notes")
    func readmeParsing() {
        let markdown = """
        # Up Next

        Shows your next meeting in the menu bar.

        - **Needs:** Calendar access.
          Read-only by default.
        - **Surfaces:** Menu bar, panel.

        ## Highlights

        ### Join in one click
        Open Zoom or Meet straight from the panel.
        <!-- preview: hero -->

        ## FAQ

        ### Does it upload my calendar?
        No, everything stays on your Mac.

        ## What's new in 1.5.0

        - Previews in the store
          with light and dark modes.
        - **Fixed:** duplicate alerts.
        """
        let about = PluginReadme.parse(markdown, version: "1.5.0")
        #expect(about.version == "1.5.0")
        #expect(about.description == "Shows your next meeting in the menu bar.")
        #expect(about.facts == [
            StoreSite.Fact(label: "Needs", text: "Calendar access. Read-only by default."),
            StoreSite.Fact(label: "Surfaces", text: "Menu bar, panel."),
        ])
        #expect(about.highlights == [
            StoreSite.Highlight(title: "Join in one click", text: "Open Zoom or Meet straight from the panel.", preview: "hero"),
        ])
        #expect(about.faq == [
            StoreSite.FAQ(question: "Does it upload my calendar?", answer: "No, everything stays on your Mac."),
        ])
        #expect(about.changes == [
            StoreSite.Change(version: "1.5.0", notes: [
                "Previews in the store with light and dark modes.",
                "**Fixed:** duplicate alerts.",
            ]),
        ])
        #expect(about.notes(for: "1.5.0")?.count == 2)
    }

    @Test("PluginIndex.download uses injected HTTPFetch, sends auth, and enforces size limits")
    func injectableIndexDownload() async throws {
        let indexURL = URL(string: "https://store.example.com/plugins/index.json")!
        let bundleURL = URL(string: "https://store.example.com/plugins/app.stackbarplugin")!
        let auth = StoreAuth([indexURL: "secret-token"])

        let payload = Data("hello-bundle".utf8)
        let fetched = try await PluginIndex.download(bundleURL, limit: 64, auth: auth) { request, _ in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
            let response = HTTPURLResponse(url: bundleURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (payload, response)
        }
        #expect(fetched == payload)

        await #expect(throws: PluginIndex.IndexError.tooLarge(bundleURL.absoluteString)) {
            _ = try await PluginIndex.download(bundleURL, limit: 4, auth: auth) { _, _ in
                let response = HTTPURLResponse(url: bundleURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (payload, response)
            }
        }

        await #expect(throws: PluginIndex.IndexError.status(bundleURL.absoluteString, 404)) {
            _ = try await PluginIndex.download(bundleURL, limit: 64) { _, _ in
                let response = HTTPURLResponse(url: bundleURL, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (Data(), response)
            }
        }
    }

    @Test("OAuthBroker refreshes expired tokens via injected TokenFetch without sockets")
    func injectableOAuthRefresh() async throws {
        let secrets = MemorySecretStore()
        let provider = OAuthProvider(
            name: "demo",
            authorizeURL: "https://auth.example.com/authorize",
            tokenURL: "https://auth.example.com/token",
            clientID: "client-123"
        )
        let expired = OAuthBroker.Token(accessToken: "old-access", refreshToken: "refresh-xyz", expiresAt: Date(timeIntervalSinceNow: -300))
        let encoded = String(decoding: try JSONEncoder().encode(expired), as: UTF8.self)
        secrets.setSecret(encoded, for: "oauth/io.test.plugin/demo")

        let broker = OAuthBroker(secrets: secrets, fetch: { request in
            #expect(request.url?.absoluteString == "https://auth.example.com/token")
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains("grant_type=refresh_token"))
            #expect(body.contains("refresh_token=refresh-xyz"))
            let json = Data(#"{"access_token":"fresh-access","expires_in":3600}"#.utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (json, response)
        }, openURL: { _ in
            Issue.record("Should refresh without opening the browser")
        })

        let token = try await broker.token(pluginID: "io.test.plugin", provider: provider)
        #expect(token == "fresh-access")
    }

    @Test("Mutex-backed host stores handle concurrent reads and writes safely")
    func mutexStoresConcurrency() async {
        let auth = StoreAuth()
        let audit = NetworkAudit()
        let limiter = RateLimiter(limit: 100, per: 60)
        let baseURL = URL(string: "https://example.com/store/index.json")!

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    auth.set([baseURL: "token-\(i)"])
                    _ = auth.authorization(for: baseURL)
                    audit.record(pluginID: "io.test.p", host: "api-\(i % 5).example.com", allowed: i % 2 == 0)
                    _ = limiter.allow("io.test.p")
                }
            }
        }
        #expect(audit.entries(for: "io.test.p").count == 5)
        #expect(auth.authorization(for: baseURL)?.hasPrefix("Bearer token-") == true)
    }
}
