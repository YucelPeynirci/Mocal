// Release signer for in-app updates (release machine only).
// Usage: swift scripts/sign-update.swift generate <new-private-key> <public-key>
//        swift scripts/sign-update.swift sign <private-key> <public-key> <Mocal.zip>   (writes Mocal.zip.sig)
// Keep the private key out of Git and back it up offline: installed apps accept only this key.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }
let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "generate" where args.count == 3:
    let key = Curve25519.Signing.PrivateKey()
    let fd = open(args[1], O_WRONLY | O_CREAT | O_EXCL, 0o600) // Never overwrite a key.
    guard fd >= 0 else { fail("Could not create a new private key file.") }
    try FileHandle(fileDescriptor: fd, closeOnDealloc: true).write(contentsOf: key.rawRepresentation)
    try key.publicKey.rawRepresentation.write(to: URL(fileURLWithPath: args[2]), options: .withoutOverwriting)
case "sign" where args.count == 4:
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: URL(fileURLWithPath: args[1])))
    guard try Data(contentsOf: URL(fileURLWithPath: args[2])) == key.publicKey.rawRepresentation else { fail("The keys do not match.") }
    let zip = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
    let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
    try key.signature(for: Data(digest.utf8)).write(to: URL(fileURLWithPath: args[3] + ".sig"))
    print("Signed \(digest)")
default: fail("See the usage at the top of this script.")
}
