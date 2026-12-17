// Verify the signed appcast before parsing the XML or touching the ZIP.
// Uses only the public key shipped with Liquid Engine.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(EXIT_FAILURE)
}

guard CommandLine.arguments.count == 4 else {
    fail("Usage: swift Scripts/VerifyUpdate.swift appcast.xml archive.zip expectedURL")
}
let args = CommandLine.arguments
let metadata = try Data(contentsOf: URL(fileURLWithPath: "Info.plist"))
guard let info = try PropertyListSerialization.propertyList(from: metadata, format: nil) as? [String: Any],
      info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
      info["SURequireSignedFeed"] as? Bool == true,
      info["SURequireFeedBundleIdentifier"] as? Bool == true,
      info["SUSignedFeedFailureExpirationInterval"] as? Int == 0,
      let raw = info["SUPublicEDKey"] as? String, let data = Data(base64Encoded: raw),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: data) else {
    fail("Invalid or incomplete Sparkle trust settings in Info.plist.")
}

// Sparkle 2.11 appends the signature and unsigned byte count as a final XML comment.
let feed = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let marker = Data("<!-- sparkle-signatures:\nedSignature: ".utf8)
guard let boundary = feed.range(of: marker, options: .backwards),
      let trailer = String(data: feed[boundary.upperBound...], encoding: .utf8),
      let signatureText = trailer.split(separator: "\n").first,
      trailer == "\(signatureText)\nlength: \(boundary.lowerBound)\n-->\n",
      let signature = Data(base64Encoded: String(signatureText)),
      key.isValidSignature(signature, for: feed[..<boundary.lowerBound]) else {
    fail("Invalid Sparkle feed signature.")
}
let xml = try XMLDocument(data: feed, options: [.nodeLoadExternalEntitiesNever])
let namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
func sparkle(_ element: XMLElement, _ name: String) -> String? {
    element.elements(forLocalName: name, uri: namespace).first?.stringValue
}
guard let channel = xml.rootElement()?.elements(forName: "channel").first,
      sparkle(channel, "bundleIdentifier") == info["CFBundleIdentifier"] as? String,
      channel.elements(forName: "item").count == 1,
      let item = channel.elements(forName: "item").first,
      sparkle(item, "version") == info["CFBundleVersion"] as? String,
      sparkle(item, "shortVersionString") == info["CFBundleShortVersionString"] as? String,
      sparkle(item, "minimumSystemVersion") == info["LSMinimumSystemVersion"] as? String,
      sparkle(item, "hardwareRequirements") == "arm64",
      let enclosure = item.elements(forName: "enclosure").first,
      enclosure.attribute(forName: "url")?.stringValue == args[3],
      let archiveSignature = enclosure.attribute(forLocalName: "edSignature", uri: namespace)?.stringValue,
      let expected = Data(base64Encoded: archiveSignature) else {
    fail("Release metadata does not match the app or the expected GitHub release URL.")
}
let zip = try Data(contentsOf: URL(fileURLWithPath: args[2]), options: .mappedIfSafe)
guard enclosure.attribute(forName: "length")?.stringValue == String(zip.count),
      key.isValidSignature(expected, for: zip) else {
    fail("Invalid Sparkle ZIP signature or size.")
}
