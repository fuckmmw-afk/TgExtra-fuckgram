import CryptoKit
import Foundation

// Ed25519 check for update manifests, called from FGNetwork.m by class name.
@objc(FGSignature)
public final class FGSignature: NSObject {
    @objc(verify:message:publicKey:)
    public static func verify(_ signature: Data, message: Data, publicKey: Data) -> Bool {
        guard #available(iOS 13.0, *),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else {
            return false
        }
        return key.isValidSignature(signature, for: message)
    }
}
