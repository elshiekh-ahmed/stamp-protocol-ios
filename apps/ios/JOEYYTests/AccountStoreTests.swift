import XCTest
@testable import JOEYY

/// Stands in for the backend's sign-in routes.
private actor FakeAuthAPI: AuthAPI {
    private(set) var signIns: [(AccountRole, SignInProof)] = []
    private(set) var refreshes: [String] = []
    private(set) var signOuts: [String] = []
    var refreshError: AuthError?
    private var issued = 0

    func setRefreshError(_ error: AuthError?) { refreshError = error }

    private func tokens(_ prefix: String) -> TokenResponse {
        issued += 1
        return TokenResponse(accessToken: "\(prefix)-access-\(issued)", expiresIn: 900, refreshToken: "\(prefix)-refresh-\(issued)")
    }

    func signIn(role: AccountRole, proof: SignInProof) async throws -> TokenResponse {
        signIns.append((role, proof))
        return tokens(role.rawValue)
    }

    private(set) var codesSent: [(CodeChannel, String)] = []

    func availableMethods() async throws -> [SignInMethod] { [.google, .email] }

    func sendCode(_ channel: CodeChannel, to target: String) async throws -> CodeSent {
        codesSent.append((channel, target))
        return CodeSent(expiresIn: 600, resendAfter: 30)
    }

    func refresh(_ refreshToken: String) async throws -> TokenResponse {
        refreshes.append(refreshToken)
        if let refreshError { throw refreshError }
        // Slow enough that overlapping callers would each refresh if the store didn't share one.
        try await Task.sleep(for: .milliseconds(50))
        return tokens(String(refreshToken.split(separator: "-")[0]))
    }

    func signOut(_ refreshToken: String) async {
        signOuts.append(refreshToken)
    }
}

@MainActor
final class AccountStoreTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_790_000_000)

    private func makeStore(api: FakeAuthAPI, store: MemorySecureStore = MemorySecureStore()) -> AccountStore {
        AccountStore(api: api, store: store, now: { [unowned self] in clock })
    }

    func testSignInKeepsEachSideSeparate() async throws {
        let api = FakeAuthAPI()
        let accounts = makeStore(api: api)
        XCTAssertNil(accounts.account(for: .customer))

        try await accounts.signIn(.customer, with: .apple(identityToken: "apple-token", nonce: "nonce"))
        XCTAssertEqual(accounts.account(for: .customer)?.method, .apple)
        XCTAssertNil(accounts.account(for: .partner), "Signing in as a customer doesn't sign in the business side")

        try await accounts.signIn(.partner, with: .code(.phone, target: "+12065550101", code: "123456"))
        let customerToken = try await accounts.accessToken(for: .customer)
        let partnerToken = try await accounts.accessToken(for: .partner)
        XCTAssertTrue(customerToken.hasPrefix("customer-"))
        XCTAssertTrue(partnerToken.hasPrefix("partner-"))
        let refreshes = await api.refreshes
        XCTAssertTrue(refreshes.isEmpty, "A fresh access token is used without refreshing")
    }

    func testSessionSurvivesRelaunchAndRefreshesOnce() async throws {
        let api = FakeAuthAPI()
        let keychain = MemorySecureStore()
        try await makeStore(api: api, store: keychain).signIn(.customer, with: .google(idToken: "id", nonce: "n"))

        // After a relaunch only the refresh token is known, so the first request refreshes.
        let relaunched = makeStore(api: api, store: keychain)
        XCTAssertEqual(relaunched.account(for: .customer)?.method, .google)
        async let first = relaunched.accessToken(for: .customer)
        async let second = relaunched.accessToken(for: .customer)
        let tokens = try await [first, second]
        XCTAssertEqual(tokens[0], tokens[1])
        let refreshes = await api.refreshes
        XCTAssertEqual(refreshes, ["customer-refresh-1"], "Overlapping requests share one refresh")
        XCTAssertNotEqual(relaunched.account(for: .customer)?.refreshToken, "customer-refresh-1", "The rotated token is saved")
    }

    func testRefreshesWhenTheAccessTokenIsAboutToExpire() async throws {
        let api = FakeAuthAPI()
        let accounts = makeStore(api: api)
        try await accounts.signIn(.partner, with: .apple(identityToken: "t", nonce: "n"))
        clock = clock.addingTimeInterval(850)
        let token = try await accounts.accessToken(for: .partner)
        XCTAssertEqual(token, "partner-access-2")
    }

    func testRevokedSessionSignsOutThatSideOnly() async throws {
        let api = FakeAuthAPI()
        let keychain = MemorySecureStore()
        let accounts = makeStore(api: api, store: keychain)
        try await accounts.signIn(.customer, with: .apple(identityToken: "t", nonce: "n"))
        try await accounts.signIn(.partner, with: .apple(identityToken: "t", nonce: "n"))
        clock = clock.addingTimeInterval(3600)
        await api.setRefreshError(.signedOut)

        do {
            _ = try await accounts.accessToken(for: .customer)
            XCTFail("Expected the customer side to be signed out")
        } catch {
            XCTAssertEqual(error as? AuthError, .signedOut)
        }
        XCTAssertNil(accounts.account(for: .customer))
        XCTAssertNil(keychain.read(AccountRole.customer.rawValue))
        XCTAssertNotNil(accounts.account(for: .partner))
    }

    func testNetworkErrorKeepsTheSession() async throws {
        let api = FakeAuthAPI()
        let accounts = makeStore(api: api)
        try await accounts.signIn(.customer, with: .apple(identityToken: "t", nonce: "n"))
        clock = clock.addingTimeInterval(3600)
        await api.setRefreshError(.network)
        do {
            _ = try await accounts.accessToken(for: .customer)
            XCTFail("Expected a network error")
        } catch {
            XCTAssertEqual(error as? AuthError, .network)
        }
        XCTAssertNotNil(accounts.account(for: .customer))
    }

    func testSignOutClearsTheDeviceAndEndsTheServerSession() async throws {
        let api = FakeAuthAPI()
        let keychain = MemorySecureStore()
        let accounts = makeStore(api: api, store: keychain)
        try await accounts.signIn(.customer, with: .apple(identityToken: "t", nonce: "n"))
        await accounts.signOut(.customer)
        XCTAssertNil(accounts.account(for: .customer))
        XCTAssertNil(keychain.read(AccountRole.customer.rawValue))
        let signOuts = await api.signOuts
        XCTAssertEqual(signOuts, ["customer-refresh-1"])
        do {
            _ = try await accounts.accessToken(for: .customer)
            XCTFail("Expected no session")
        } catch {
            XCTAssertEqual(error as? AuthError, .signedOut)
        }
    }

    func testEmailCodeSignInIsItsOwnMethod() async throws {
        let api = FakeAuthAPI()
        let accounts = makeStore(api: api)
        let methods = try await accounts.availableMethods()
        XCTAssertEqual(methods, [.google, .email])
        _ = try await accounts.sendCode(.email, to: "pat@example.com")
        let sent = await api.codesSent
        XCTAssertEqual(sent.map { $0.0 }, [.email])
        XCTAssertEqual(sent.map { $0.1 }, ["pat@example.com"])
        try await accounts.signIn(.customer, with: .code(.email, target: "pat@example.com", code: "123456"))
        XCTAssertEqual(accounts.account(for: .customer)?.method, .email)
        XCTAssertNil(accounts.account(for: .partner))
    }

    func testEmailFormatting() {
        XCTAssertEqual(EmailFormat.normalized("  Pat.Owner@Example.COM "), "pat.owner@example.com")
        XCTAssertNil(EmailFormat.normalized("pat"))
        XCTAssertNil(EmailFormat.normalized("pat@example"))
        XCTAssertNil(EmailFormat.normalized("pat smith@example.com"))
        XCTAssertNil(EmailFormat.normalized("@example.com"))
    }

    func testPhoneNumberFormatting() {
        XCTAssertEqual(PhoneNumberFormat.e164("(206) 555-0101"), "+12065550101")
        XCTAssertEqual(PhoneNumberFormat.e164("1 206 555 0101"), "+12065550101")
        XCTAssertEqual(PhoneNumberFormat.e164("+44 7700 900123"), "+447700900123")
        XCTAssertNil(PhoneNumberFormat.e164("555-0101"))
        XCTAssertNil(PhoneNumberFormat.e164("+0 123 456 789"))
    }

    func testSignInCrypto() {
        // RFC 7636-style S256 challenge, checked against Node's crypto.
        XCTAssertEqual(
            SignInCrypto.codeChallenge(for: "dBjftJeZ4CVP-mA9o1lI7Nz5SyAi0Rps2gh1rOT6Dr0"),
            "dXFnLMOZnAvhfGNN4hEU5gE26h_UxRrgr2x9CQOMg6o"
        )
        XCTAssertEqual(SignInCrypto.sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let nonce = SignInCrypto.randomString()
        XCTAssertEqual(nonce.count, 43)
        XCTAssertNotEqual(nonce, SignInCrypto.randomString())
    }

    func testGoogleRedirectUsesTheReversedClientID() throws {
        let google = GoogleOAuth(clientID: "123-abc.apps.googleusercontent.com")
        XCTAssertEqual(google.callbackScheme, "com.googleusercontent.apps.123-abc")
        let url = google.authorizationURL(codeChallenge: "challenge", state: "state", nonce: "nonce")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "redirect_uri" }?.value, "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(items.first { $0.name == "code_challenge_method" }?.value, "S256")
        XCTAssertEqual(items.first { $0.name == "nonce" }?.value, "nonce")
        XCTAssertEqual(items.first { $0.name == "scope" }?.value, "openid email")

        let callback = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?state=state&code=auth-code")!
        XCTAssertEqual(try google.code(from: callback, state: "state"), "auth-code")
        XCTAssertThrowsError(try google.code(from: callback, state: "other"))

        let configured = try XCTUnwrap(AppConfiguration.googleIOSClientID)
        XCTAssertEqual(
            GoogleOAuth(clientID: configured).redirectURI,
            "com.googleusercontent.apps.461007702405-0fe1j629n2a79j3n0ss2mkoso67l9gqq:/oauth2redirect"
        )
    }

    func testAPIAddressPrefersOverrideThenBuildSettingThenLocalhost() {
        let hosted = "https://api.example.com"
        XCTAssertEqual(AppConfiguration.resolveAPIBaseURL(override: "http://192.168.1.20:8080", built: hosted).absoluteString, "http://192.168.1.20:8080")
        XCTAssertEqual(AppConfiguration.resolveAPIBaseURL(override: nil, built: hosted).absoluteString, hosted)
        XCTAssertEqual(AppConfiguration.resolveAPIBaseURL(override: "  ", built: " \(hosted) ").absoluteString, hosted)
        XCTAssertEqual(AppConfiguration.resolveAPIBaseURL(override: "not a url", built: hosted).absoluteString, hosted)
        // An unset build setting leaves an empty value in Info.plist.
        XCTAssertEqual(AppConfiguration.resolveAPIBaseURL(override: nil, built: "").absoluteString, "http://localhost:8080")
        XCTAssertEqual(AppConfiguration.resolveAPIBaseURL(override: "ftp://example.com", built: nil).absoluteString, "http://localhost:8080")
        // Unit tests run a Debug build, which points at localhost.
        XCTAssertEqual(AppConfiguration.builtInAPIBaseURL.absoluteString, "http://localhost:8080")
    }

    func testSignInAddressPrefersOverridesThenBuildSettingThenAPIBaseURL() {
        let node = "https://node.example.com"
        let dotnet = "https://dotnet.example.com"
        let apiOverride = "http://192.168.1.20:8080"
        let signInOverride = "http://192.168.1.20:8081"

        XCTAssertEqual(
            AppConfiguration.resolveSignInBaseURL(signInOverride: nil, apiOverride: nil, builtSignIn: dotnet, builtAPI: node).absoluteString,
            dotnet
        )
        XCTAssertEqual(
            AppConfiguration.resolveSignInBaseURL(signInOverride: nil, apiOverride: nil, builtSignIn: "", builtAPI: node).absoluteString,
            node
        )
        XCTAssertEqual(
            AppConfiguration.resolveSignInBaseURL(signInOverride: nil, apiOverride: nil, builtSignIn: nil, builtAPI: nil).absoluteString,
            "http://localhost:8080"
        )
        XCTAssertEqual(
            AppConfiguration.resolveSignInBaseURL(signInOverride: nil, apiOverride: apiOverride, builtSignIn: dotnet, builtAPI: node).absoluteString,
            apiOverride
        )
        XCTAssertEqual(
            AppConfiguration.resolveSignInBaseURL(signInOverride: signInOverride, apiOverride: apiOverride, builtSignIn: dotnet, builtAPI: node).absoluteString,
            signInOverride
        )
        // Debug leaves JOEYY_SIGN_IN_BASE_URL empty, so it falls back to JOEYY_API_BASE_URL (localhost).
        XCTAssertEqual(AppConfiguration.builtInSignInBaseURL.absoluteString, "http://localhost:8080")
    }

    func testHTTPAuthAPISplitsProviderSignInAndSessionsFromMethodsAndCodes() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthRoutingFixture.self]
        let session = URLSession(configuration: configuration)
        let nodeURL = try XCTUnwrap(URL(string: "https://node.joeyy.test"))
        let dotnetURL = try XCTUnwrap(URL(string: "https://dotnet.joeyy.test"))

        AuthRoutingFixture.reset()
        let splitAPI = HTTPAuthAPI(baseURL: nodeURL, signInBaseURL: dotnetURL, session: session)
        let methods = try await splitAPI.availableMethods()
        XCTAssertEqual(methods, [.google, .email])
        _ = try await splitAPI.sendCode(.email, to: "pat@example.com")
        _ = try await splitAPI.sendCode(.phone, to: "+12065550101")
        _ = try await splitAPI.signIn(role: .customer, proof: .code(.email, target: "pat@example.com", code: "123456"))
        _ = try await splitAPI.signIn(role: .partner, proof: .code(.phone, target: "+12065550101", code: "654321"))
        _ = try await splitAPI.signIn(role: .customer, proof: .google(idToken: "g-token", nonce: "nonce-123456789012"))
        _ = try await splitAPI.signIn(role: .partner, proof: .apple(identityToken: "a-token", nonce: "nonce-123456789012"))
        _ = try await splitAPI.refresh("r1")
        await splitAPI.signOut("r2")

        XCTAssertEqual(AuthRoutingFixture.takeRecorded(), [
            "GET node.joeyy.test/v1/auth/methods",
            "POST node.joeyy.test/v1/auth/email/start",
            "POST node.joeyy.test/v1/auth/phone/start",
            "POST node.joeyy.test/v1/auth/email/verify",
            "POST node.joeyy.test/v1/auth/phone/verify",
            "POST dotnet.joeyy.test/v1/auth/google",
            "POST dotnet.joeyy.test/v1/auth/apple",
            "POST dotnet.joeyy.test/v1/auth/refresh",
            "POST dotnet.joeyy.test/v1/auth/sign-out",
        ])

        // Omitting signInBaseURL sends everything to baseURL.
        let singleAPI = HTTPAuthAPI(baseURL: nodeURL, session: session)
        _ = try await singleAPI.signIn(role: .customer, proof: .google(idToken: "g-token", nonce: "nonce-123456789012"))
        _ = try await singleAPI.refresh("r1")
        await singleAPI.signOut("r2")

        XCTAssertEqual(AuthRoutingFixture.takeRecorded(), [
            "POST node.joeyy.test/v1/auth/google",
            "POST node.joeyy.test/v1/auth/refresh",
            "POST node.joeyy.test/v1/auth/sign-out",
        ])
    }
}

private final class AuthRoutingFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded: [String] = []

    static func reset() {
        lock.lock()
        recorded.removeAll()
        lock.unlock()
    }

    static func takeRecorded() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let items = recorded
        recorded.removeAll()
        return items
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let method = request.httpMethod ?? "GET"
        Self.lock.lock()
        Self.recorded.append("\(method) \(host)\(url.path())")
        Self.lock.unlock()

        let status: Int
        let data: Data
        if url.path() == "/v1/auth/methods" {
            status = 200
            data = Data(#"{"methods":["google","email"]}"#.utf8)
        } else if url.path().hasSuffix("/start") {
            status = 202
            data = Data(#"{"expiresIn":600,"resendAfter":30}"#.utf8)
        } else if url.path() == "/v1/auth/sign-out" {
            status = 204
            data = Data()
        } else {
            status = 200
            data = Data(#"{"accessToken":"access-1","tokenType":"Bearer","expiresIn":900,"refreshToken":"refresh-1"}"#.utf8)
        }

        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
