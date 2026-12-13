import CryptoKit
import Foundation
import Security

struct UntrustedServerCertError: Error, Equatable {
    let hostPortKey: String
    let sha256Fingerprint: String
    let subject: String
}

/// 单服务器自签证书 SHA-256 指纹信任库（1:1 照抄安卓 ServerCertTrustStore.kt）：
/// - 校验必须带主机名（SecPolicyCreateSSL(true, host)）
/// - 画廊地址校验失败直接拒绝，绝不走自签信任
/// - 其他服务器同意后只信任该 host:port 的这一张证书
final class ServerCertTrustStore: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults?
    private let storageKey = "liuguang_trusted_certs_v1"
    private var pinnedByHostPort: [String: String] = [:]

    init(userDefaults: UserDefaults? = .standard, initialPins: [String: String] = [:]) {
        self.defaults = userDefaults
        if let saved = userDefaults?.dictionary(forKey: storageKey) as? [String: String] {
            for (k, v) in saved {
                let nk = Self.normalizeHostPort(k)
                let nv = Self.normalizeFingerprint(v)
                if !nk.isEmpty && !nv.isEmpty { pinnedByHostPort[nk] = nv }
            }
        }
        for (k, v) in initialPins {
            let nk = Self.normalizeHostPort(k)
            let nv = Self.normalizeFingerprint(v)
            if !nk.isEmpty && !nv.isEmpty { pinnedByHostPort[nk] = nv }
        }
    }

    func trust(hostPortKey: String, sha256Fingerprint: String) {
        let nk = Self.normalizeHostPort(hostPortKey)
        let nv = Self.normalizeFingerprint(sha256Fingerprint)
        guard !nk.isEmpty, !nv.isEmpty else { return }
        lock.lock()
        pinnedByHostPort[nk] = nv
        let snapshot = pinnedByHostPort
        lock.unlock()
        defaults?.set(snapshot, forKey: storageKey)
    }

    func revoke(hostPortKey: String) {
        let nk = Self.normalizeHostPort(hostPortKey)
        guard !nk.isEmpty else { return }
        lock.lock()
        pinnedByHostPort.removeValue(forKey: nk)
        let snapshot = pinnedByHostPort
        lock.unlock()
        defaults?.set(snapshot, forKey: storageKey)
    }

    func isTrusted(hostPortKey: String, sha256Fingerprint: String) -> Bool {
        let nk = Self.normalizeHostPort(hostPortKey)
        let nv = Self.normalizeFingerprint(sha256Fingerprint)
        guard !nk.isEmpty, !nv.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return pinnedByHostPort[nk] == nv
    }

    func pinnedFingerprint(for hostPortKey: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return pinnedByHostPort[Self.normalizeHostPort(hostPortKey)]
    }

    static func normalizeHostPort(_ hostPort: String) -> String {
        hostPort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizeFingerprint(_ fp: String) -> String {
        fp.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
    }

    static func sha256Fingerprint(of derData: Data) -> String {
        let digest = SHA256.hash(data: derData)
        return digest.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// URLSessionDelegate 证书校验器：带主机名校验；非画廊服若失败则检查单服指纹信任并记录待确认证书信息。
final class LgURLSessionTrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let trustStore: ServerCertTrustStore
    private let lock = NSLock()
    private var lastUntrustedByHost: [String: UntrustedServerCertError] = [:]

    init(trustStore: ServerCertTrustStore) {
        self.trustStore = trustStore
    }

    func consumeUntrustedCertError(for hostPortKey: String) -> UntrustedServerCertError? {
        let key = ServerCertTrustStore.normalizeHostPort(hostPortKey)
        lock.lock()
        defer { lock.unlock() }
        return lastUntrustedByHost.removeValue(forKey: key)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let host = space.host
        let port = space.port > 0 ? space.port : 443
        let hostPortKey = ServerCertTrustStore.normalizeHostPort("\(host):\(port)")

        // 强制带主机名的系统 CA 校验
        let policy = SecPolicyCreateSSL(true, host as CFString)
        SecTrustSetPolicies(serverTrust, policy)
        var error: CFError?
        if SecTrustEvaluateWithError(serverTrust, &error) {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        // 流光画廊地址绝不走自签信任，直接拒绝
        if ServerProfile.isGalleryUrl(host) {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let fp = ServerCertTrustStore.sha256Fingerprint(of: der)

        if trustStore.isTrusted(hostPortKey: hostPortKey, sha256Fingerprint: fp) {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        let subject = (SecCertificateCopySubjectSummary(leaf) as String?) ?? host
        lock.lock()
        lastUntrustedByHost[hostPortKey] = UntrustedServerCertError(
            hostPortKey: hostPortKey,
            sha256Fingerprint: fp,
            subject: subject
        )
        lock.unlock()
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}
