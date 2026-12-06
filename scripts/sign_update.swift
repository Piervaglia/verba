// Signs what installed copies download, so an update is trusted because of who signed it,
// not because of where it came from.
//
//   swift scripts/sign_update.swift keygen <private-key-file>   prints the public key
//   swift scripts/sign_update.swift public <private-key-file>   prints the public key again
//   swift scripts/sign_update.swift sign <private-key-file> <file>   prints the signature
//
// Ed25519 through CryptoKit. The private key never goes in the repository or on the site:
// scripts/release.sh keeps it in ~/.detta-release-key. Lose it and installed copies can no
// longer be updated (they must reinstall with the line from the page); leak it and anyone
// holding the site could push code to them.
import CryptoKit
import Foundation

let args = CommandLine.arguments
func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}
guard args.count >= 3 else { fail("usage: keygen|public|sign <private-key-file> [file]") }
let keyURL = URL(fileURLWithPath: args[2])

switch args[1] {
case "keygen":
    guard !FileManager.default.fileExists(atPath: keyURL.path) else { fail("\(keyURL.path) exists already") }
    let key = Curve25519.Signing.PrivateKey()
    FileManager.default.createFile(atPath: keyURL.path, contents: key.rawRepresentation.base64EncodedData(),
                                   attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public", "sign":
    guard let text = try? String(contentsOf: keyURL, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read \(keyURL.path)") }
    if args[1] == "public" {
        print(key.publicKey.rawRepresentation.base64EncodedString())
    } else {
        guard args.count >= 4, let data = FileManager.default.contents(atPath: args[3]) else { fail("cannot read the file to sign") }
        print(try key.signature(for: data).base64EncodedString())
    }
default:
    fail("unknown command \(args[1])")
}
