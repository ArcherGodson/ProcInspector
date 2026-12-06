import Foundation
import Security
import CProcInspector

/// Code-signing inspection via Security.framework.
public enum CodeSigning {

    /// Inspect the code signature of the executable at `path`.
    /// Never throws; returns .unknown on any internal failure.
    public static func inspect(path: String) -> SigningInfo {
        guard !path.isEmpty else { return SigningInfo(status: .unknown) }
        var staticCode: SecStaticCode?
        let url = URL(fileURLWithPath: path) as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return SigningInfo(status: .unknown)
        }
        var info: CFDictionary?
        // Signing info only — requirement/dynamic info triggers trust evaluation (very slow).
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return SigningInfo(status: .unknown)
        }

        let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let identifier = dict[kSecCodeInfoIdentifier as String] as? String
        let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any]

        // Certificate chain (may be absent for adhoc signatures).
        let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []

        // Validity check for unsigned detection.
        let validityErr = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil)

        if certs.isEmpty {
            // No certificate chain → adhoc (or validity failed entirely).
            if validityErr == errSecSuccess {
                return SigningInfo(status: .adhoc, teamID: nil, identifier: identifier, entitlements: entitlements)
            }
            return SigningInfo(status: .unsigned, teamID: nil, identifier: identifier, entitlements: entitlements)
        }

        // Apple platform binaries: cert chain contains an Apple CA.
        let isApple = certs.contains { cert in
            var name: CFString?
            guard SecCertificateCopyCommonName(cert, &name) == errSecSuccess,
                  let n = name as String? else { return false }
            return n.localizedCaseInsensitiveContains("apple")
        }

        if isApple {
            return SigningInfo(status: .apple, teamID: teamID, identifier: identifier, entitlements: entitlements)
        }
        if validityErr == errSecSuccess {
            return SigningInfo(status: .signed, teamID: teamID, identifier: identifier, entitlements: entitlements)
        }
        return SigningInfo(status: .unsigned, teamID: nil, identifier: identifier, entitlements: entitlements)
    }

    /// Cache of signing info by path (signatures don't change often).
    public actor SigningCache {
        public static let shared = SigningCache()
        private var cache: [String: SigningInfo] = [:]

        public func info(forPath path: String) -> SigningInfo {
            if let hit = cache[path] { return hit }
            let info = CodeSigning.inspect(path: path)
            if cache.count > 4096 { cache.removeAll() }
            cache[path] = info
            return info
        }

        public func info(forPid pid: pid_t) -> SigningInfo {
            let path = ProcInfo.path(pid)
            return info(forPath: path)
        }
    }
}
