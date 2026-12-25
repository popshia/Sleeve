// Signs updates, so the app only installs a dmg made by whoever holds the private key.
//   swift scripts/signing.swift keygen           make the key once; prints the public key for project.yml
//   swift scripts/signing.swift sign <file>      print the file's signature (base64)
//   swift scripts/signing.swift verify <file> <signature file> <public key>
// The private key is ~/.config/sleeve/update-key. Keep a copy somewhere safe and never commit it: without it, apps
// that know the public key can't be updated any more.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }
let fm = FileManager.default
let keyFile = ProcessInfo.processInfo.environment["SLEEVE_KEY_FILE"].map { URL(fileURLWithPath: $0) }
    ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/sleeve/update-key")
let args = Array(CommandLine.arguments.dropFirst())

switch args.first {
case "keygen":
    guard !fm.fileExists(atPath: keyFile.path) else { fail("\(keyFile.path) exists already; not replacing it.") }
    let key = Curve25519.Signing.PrivateKey()
    try fm.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard fm.createFile(atPath: keyFile.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600])
    else { fail("Can't write \(keyFile.path).") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign" where args.count == 2:
    guard let raw = try? String(contentsOf: keyFile, encoding: .utf8), let data = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("No private key at \(keyFile.path).") }
    print(try key.signature(for: Data(contentsOf: URL(fileURLWithPath: args[1]))).base64EncodedString())
case "verify" where args.count == 4:
    let text = try String(contentsOf: URL(fileURLWithPath: args[2]), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let signature = Data(base64Encoded: text), let raw = Data(base64Encoded: args[3]),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
          key.isValidSignature(signature, for: try Data(contentsOf: URL(fileURLWithPath: args[1]))) else { fail("The signature doesn't match.") }
default:
    fail("usage: signing.swift keygen | sign <file> | verify <file> <signature file> <public key>")
}
