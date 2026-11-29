import Crypto
import Darwin
import Foundation
import NIOCore
import NIOEmbedded
import NIOSSL
import SwiftASN1
import X509

// MARK: - Client Transport Abstraction (Plain TCP FD vs In-Memory BoringSSL TLS)

protocol ClientTransport: AnyObject, Sendable {
    /// Reads up to `maxBytes` plaintext bytes, waiting up to `timeoutMs` if no data is buffered.
    /// Returns empty `Data` on clean EOF, `nil` on timeout or fatal I/O error.
    func read(maxBytes: Int, timeoutMs: Int32) -> Data?
    /// Writes all plaintext bytes to the peer (encrypting if TLS).
    func writeAll(_ data: Data) -> Bool
    /// Closes the transport cleanly (sending TLS close_notify if applicable).
    func close()
}

final class RawFDTransport: ClientTransport, @unchecked Sendable {
    let fd: Int32
    private var closed = false

    init(fd: Int32) {
        self.fd = fd
    }

    func read(maxBytes: Int, timeoutMs: Int32) -> Data? {
        if timeoutMs >= 0 {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while true {
                let rc = Darwin.poll(&pfd, 1, timeoutMs)
                if rc < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if rc == 0 { return nil }
                if (pfd.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 { break }
            }
        }
        var buf = [UInt8](repeating: 0, count: maxBytes)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { return Data() }
            return Data(buf[0..<n])
        }
    }

    func writeAll(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var off = 0
            while off < data.count {
                let n = Darwin.write(fd, base.advanced(by: off), data.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                off += n
            }
            return true
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        Darwin.close(fd)
    }
}

/// Pure in-memory BoringSSL TLS 1.2/1.3 server stream layered directly on an accepted POSIX socket FD
/// via `NIOEmbedded.EmbeddedChannel` + `NIOSSLServerHandler`. Zero macOS Keychain calls.
final class MITMTLSTransport: ClientTransport, @unchecked Sendable {
    private let fd: Int32
    private let channel: EmbeddedChannel
    private let lock = NSLock()
    private var plainQueue = Data()
    private var sawEOF = false
    private var closed = false

    init(fd: Int32, sslContext: NIOSSLContext, initialWireBytes: Data = Data()) throws {
        self.fd = fd
        self.channel = EmbeddedChannel()
        try self.channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: sslContext))
        // Activate channel so NIOSSLServerHandler enters server handshake state
        let dummyAddr = try SocketAddress(ipAddress: "127.0.0.1", port: 443)
        try self.channel.connect(to: dummyAddr).wait()
        if !initialWireBytes.isEmpty {
            try feedWireBytesLocked(initialWireBytes)
        }
    }

    private func flushEncryptedOutboundLocked() -> Bool {
        while true {
            guard let outBuf: ByteBuffer = try? channel.readOutbound(as: ByteBuffer.self) else {
                break
            }
            guard outBuf.readableBytes > 0 else { continue }
            let ok = outBuf.withUnsafeReadableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return true }
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: off), raw.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    if n == 0 { return false }
                    off += n
                }
                return true
            }
            if !ok { return false }
        }
        return true
    }

    private func drainDecryptedInboundLocked() {
        while let inBuf: ByteBuffer = try? channel.readInbound(as: ByteBuffer.self) {
            if let bytes = inBuf.getBytes(at: inBuf.readerIndex, length: inBuf.readableBytes), !bytes.isEmpty {
                plainQueue.append(contentsOf: bytes)
            }
        }
    }

    private func feedWireBytesLocked(_ data: Data) throws {
        var buf = channel.allocator.buffer(capacity: data.count)
        buf.writeBytes(data)
        try channel.writeInbound(buf)
        _ = flushEncryptedOutboundLocked()
        drainDecryptedInboundLocked()
    }

    func read(maxBytes: Int, timeoutMs: Int32) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        while plainQueue.isEmpty && !sawEOF && !closed {
            if timeoutMs >= 0 {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let rc = Darwin.poll(&pfd, 1, timeoutMs)
                if rc < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if rc == 0 { return nil }
            }
            var wire = [UInt8](repeating: 0, count: 16384)
            let n = Darwin.read(fd, &wire, wire.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                sawEOF = true
                break
            }
            do {
                try feedWireBytesLocked(Data(wire[0..<n]))
            } catch {
                _ = flushEncryptedOutboundLocked()
                return nil
            }
        }

        if plainQueue.isEmpty {
            return sawEOF ? Data() : nil
        }
        let take = min(maxBytes, plainQueue.count)
        let out = Data(plainQueue.prefix(take))
        plainQueue.removeFirst(take)
        return out
    }

    func writeAll(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return false }
        if data.isEmpty { return true }
        var buf = channel.allocator.buffer(capacity: data.count)
        buf.writeBytes(data)
        do {
            try channel.writeOutbound(buf)
            return flushEncryptedOutboundLocked()
        } catch {
            return false
        }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        _ = try? channel.finish(acceptAlreadyClosed: true)
        _ = flushEncryptedOutboundLocked()
        Darwin.close(fd)
    }
}

// MARK: - Local Per-Machine Root CA & Selective Leaf Cert Minting

final class MITMManager: @unchecked Sendable {
    private struct CachedHostContext {
        let context: NIOSSLContext
        let expiresAt: Date
    }

    private let lock = NSLock()
    private let caKey: P256.Signing.PrivateKey
    private let caCertificate: Certificate
    private let caKeyIdentifier: ArraySlice<UInt8>
    private let caNIOSSLCert: NIOSSLCertificate

    let caCertPath: String
    let caBundlePath: String
    let caFingerprintSHA256: String

    private var leafCache: [String: CachedHostContext] = [:]
    private let maxCacheEntries = 256

    init?(vaultDirPath: String, runDirPath: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: vaultDirPath, withIntermediateDirectories: true)
        chmod(vaultDirPath, 0o700)
        try? fm.createDirectory(atPath: runDirPath, withIntermediateDirectories: true)
        chmod(runDirPath, 0o700)

        let keyPath = (vaultDirPath as NSString).appendingPathComponent("proxy-ca-key.pem")
        let certPath = (runDirPath as NSString).appendingPathComponent("proxy-ca.crt")
        let bundlePath = (runDirPath as NSString).appendingPathComponent("ca-bundle.pem")

        self.caCertPath = certPath
        self.caBundlePath = bundlePath

        let loadedPair: (P256.Signing.PrivateKey, Certificate)? = {
            guard let keyPEM = try? String(contentsOfFile: keyPath, encoding: .utf8),
                  let certPEM = try? String(contentsOfFile: certPath, encoding: .utf8),
                  let key = try? P256.Signing.PrivateKey(pemRepresentation: keyPEM),
                  let cert = try? Certificate(pemEncoded: certPEM),
                  cert.notValidAfter > Date().addingTimeInterval(30 * 24 * 3600) else {
                return nil
            }
            return (key, cert)
        }()

        let finalKey: P256.Signing.PrivateKey
        let finalCert: Certificate
        let finalCertPEM: String

        if let (k, c) = loadedPair, let pem = try? c.serializeAsPEM().pemString {
            finalKey = k
            finalCert = c
            finalCertPEM = pem
        } else {
            do {
                let (k, c, pem) = try Self.generateRootCA()
                try k.pemRepresentation.write(toFile: keyPath, atomically: true, encoding: .utf8)
                chmod(keyPath, 0o600)
                // Exclude private CA key from Time Machine backups
                var keyURL = URL(fileURLWithPath: keyPath)
                var resVals = URLResourceValues()
                resVals.isExcludedFromBackup = true
                try? keyURL.setResourceValues(resVals)

                try pem.write(toFile: certPath, atomically: true, encoding: .utf8)
                chmod(certPath, 0o644)

                finalKey = k
                finalCert = c
                finalCertPEM = pem
            } catch {
                fputs("boobox-proxy: failed to generate local CA: \(error)\n", stderr)
                return nil
            }
        }

        // Always keep merged CA bundle (/etc/ssl/cert.pem + local CA) up to date
        let systemRoots = (try? String(contentsOfFile: "/etc/ssl/cert.pem", encoding: .utf8)) ?? ""
        let mergedBundle = systemRoots + "\n# boo_box Local Proxy CA\n" + finalCertPEM + "\n"
        try? mergedBundle.write(toFile: bundlePath, atomically: true, encoding: .utf8)
        chmod(bundlePath, 0o644)

        guard let nioCACert = try? NIOSSLCertificate(bytes: Array(finalCertPEM.utf8), format: .pem) else {
            return nil
        }

        var derSerializer = DER.Serializer()
        try? derSerializer.serialize(finalCert)
        let fpDigest = SHA256.hash(data: Data(derSerializer.serializedBytes))
        self.caFingerprintSHA256 = fpDigest.map { String(format: "%02X", $0) }.joined()

        self.caKey = finalKey
        self.caCertificate = finalCert
        self.caKeyIdentifier = ArraySlice(Array(SHA256.hash(data: finalKey.publicKey.x963Representation)).prefix(20))
        self.caNIOSSLCert = nioCACert
    }

    private static func generateRootCA() throws -> (P256.Signing.PrivateKey, Certificate, String) {
        let key = P256.Signing.PrivateKey()
        let signingKey = Certificate.PrivateKey(key)
        let keyID = ArraySlice(Array(SHA256.hash(data: key.publicKey.x963Representation)).prefix(20))
        let name = try DistinguishedName {
            CommonName("boo_box Local Proxy CA")
            OrganizationName("boo_box")
        }
        let now = Date()
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: signingKey.publicKey,
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(10 * 365 * 24 * 3600),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                SubjectKeyIdentifier(keyIdentifier: keyID)
                AuthorityKeyIdentifier(keyIdentifier: keyID)
            },
            issuerPrivateKey: signingKey
        )
        let pem = try cert.serializeAsPEM().pemString
        return (key, cert, pem)
    }

    /// Returns (and caches in RAM) a BoringSSL `NIOSSLContext` with an on-the-fly ECDSA leaf cert
    /// signed by our local CA for `host`. Includes AKI + SKI + SAN for OpenSSL 3 / Python 3.14 / macOS compliance.
    func sslContext(for host: String) throws -> NIOSSLContext {
        let keyHost = host.lowercased()
        let now = Date()

        lock.lock()
        if let cached = leafCache[keyHost], cached.expiresAt > now.addingTimeInterval(300) {
            lock.unlock()
            return cached.context
        }
        lock.unlock()

        let leafKey = P256.Signing.PrivateKey()
        let leafSigningKey = Certificate.PrivateKey(leafKey)
        let caSigningKey = Certificate.PrivateKey(caKey)
        let leafKeyID = ArraySlice(Array(SHA256.hash(data: leafKey.publicKey.x963Representation)).prefix(20))

        let subject = try DistinguishedName {
            CommonName(keyHost)
            OrganizationName("boo_box Local Proxy")
        }

        let sanEntries: [GeneralName]
        if let ipBytes = Self.parseIPAddressBytes(keyHost) {
            sanEntries = [.ipAddress(ASN1OctetString(contentBytes: ArraySlice(ipBytes)))]
        } else {
            sanEntries = [.dnsName(keyHost)]
        }

        let expires = now.addingTimeInterval(24 * 3600)
        let leafCert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: leafSigningKey.publicKey,
            notValidBefore: now.addingTimeInterval(-300),
            notValidAfter: expires,
            issuer: caCertificate.subject,
            subject: subject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true, keyEncipherment: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectKeyIdentifier(keyIdentifier: leafKeyID)
                AuthorityKeyIdentifier(keyIdentifier: caKeyIdentifier)
                SubjectAlternativeNames(sanEntries)
            },
            issuerPrivateKey: caSigningKey
        )

        let leafPEM = try leafCert.serializeAsPEM().pemString
        let leafKeyPEM = leafKey.pemRepresentation
        let nioLeafCert = try NIOSSLCertificate(bytes: Array(leafPEM.utf8), format: .pem)
        let nioLeafKey = try NIOSSLPrivateKey(bytes: Array(leafKeyPEM.utf8), format: .pem)

        var tlsConfig = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(nioLeafCert), .certificate(caNIOSSLCert)],
            privateKey: .privateKey(nioLeafKey)
        )
        tlsConfig.minimumTLSVersion = .tlsv12
        tlsConfig.applicationProtocols = ["http/1.1"]

        let ctx = try NIOSSLContext(configuration: tlsConfig)

        lock.lock()
        if leafCache.count >= maxCacheEntries {
            leafCache.removeAll(keepingCapacity: true)
        }
        leafCache[keyHost] = CachedHostContext(context: ctx, expiresAt: expires)
        lock.unlock()

        return ctx
    }

    private static func parseIPAddressBytes(_ host: String) -> [UInt8]? {
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            return withUnsafeBytes(of: &addr4) { Array($0) }
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, host, &addr6) == 1 {
            return withUnsafeBytes(of: &addr6) { Array($0) }
        }
        return nil
    }
}
