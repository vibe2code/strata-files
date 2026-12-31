// Checks an update the way an installed copy does: the archive's EdDSA signature against the app's SUPublicEDKey.
//
//   swift macos15/verify-update.swift "build/Strata Files.app" dist/Strata.zip <base64 signature>
import CryptoKit
import Foundation

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data("Update check failed: \(reason)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else { fail("pass the app, the archive and its signature") }
let plist = URL(filePath: arguments[1]).appending(path: "Contents/Info.plist")
guard let info = NSDictionary(contentsOf: plist),
      let encodedKey = info["SUPublicEDKey"] as? String, let key = Data(base64Encoded: encodedKey),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else {
    fail("the app has no usable SUPublicEDKey")
}
guard let signature = Data(base64Encoded: arguments[3]) else { fail("the signature is not base64") }
guard let archive = FileManager.default.contents(atPath: arguments[2]) else { fail("cannot read \(arguments[2])") }
guard publicKey.isValidSignature(signature, for: archive) else {
    fail("the signing key does not match SUPublicEDKey in Resources/Info.plist; installed copies would refuse this update")
}
print("The update's signature matches the app's SUPublicEDKey.")
