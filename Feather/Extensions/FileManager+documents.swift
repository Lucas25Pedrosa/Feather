//
//  FileManager+documents.swift
//  Feather
//
//  Created by samara on 11.04.2025.
//

import Foundation

extension FileManager {


	/// Private storage for Fully Local TLS material.
	var fullyLocalTLS: URL {
		let applicationSupport =
			urls(for: .applicationSupportDirectory, in: .userDomainMask).first
			?? URL.documentsDirectory.appendingPathComponent("Application Support", isDirectory: true)

		return applicationSupport.appendingPathComponent("FeatherTLS", isDirectory: true)
	}

	/// Returns a file inside the private Fully Local TLS directory.
	func fullyLocalTLS(_ filename: String) -> URL {
		fullyLocalTLS.appendingPathComponent(filename)
	}

	/// Reads the atomically stored TLS generation; falls back to the 3.5.0 files.
	func loadFullyLocalTLS() -> FullyLocalTLSMaterial? {
		let url = fullyLocalTLS("material.plist")
		if fileExists(atPath: url.path) {
			guard let data = try? Data(contentsOf: url),
			      let material = try? PropertyListDecoder().decode(FullyLocalTLSMaterial.self, from: data),
			      !material.cert.isEmpty, !material.key.isEmpty, !material.commonName.isEmpty else { return nil }
			return material
		}
		let certURL = fullyLocalTLS("server.crt")
		guard let cert = try? String(contentsOf: certURL, encoding: .utf8),
		      let key = try? String(contentsOf: fullyLocalTLS("server.pem"), encoding: .utf8),
		      let name = try? String(contentsOf: fullyLocalTLS("commonName.txt"), encoding: .utf8),
		      !cert.isEmpty, !key.isEmpty, !name.isEmpty else { return nil }
		let date = (try? attributesOfItem(atPath: certURL.path))?[.modificationDate] as? Date
		return FullyLocalTLSMaterial(cert: cert, key: key,
			commonName: name.trimmingCharacters(in: .whitespacesAndNewlines), installedAt: date)
	}

	func storeFullyLocalTLS(cert: String, key: String, commonName: String) throws {
		let material = FullyLocalTLSMaterial(cert: cert, key: key, commonName: commonName, installedAt: Date())
		let info = try material.validate()
		if let previous = loadFullyLocalTLS(), let old = try? previous.information() {
			guard info.notAfter >= old.notAfter else { throw FullyLocalTLSError.olderCertificate }
			if info.fingerprint == old.fingerprint,
			   previous.key == key, previous.cert == cert, previous.commonName == commonName {
				return
			}
		}
		let directory = fullyLocalTLS
		try createDirectory(at: directory, withIntermediateDirectories: true)
		let data = try PropertyListEncoder().encode(material)
		try data.write(to: fullyLocalTLS("material.plist"),
			options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
	}

	var hasFullyLocalTLS: Bool { loadFullyLocalTLS() != nil }

	/// Removes all locally stored Fully Local TLS material.
	func removeFullyLocalTLS() throws {
		let directory = fullyLocalTLS
		if fileExists(atPath: directory.path) {
			try removeItem(at: directory)
		}
	}
	/// Gives apps Signed directory
	var archives: URL {
		URL.documentsDirectory.appendingPathComponent("Archives")
	}
	
	/// Gives apps Signed directory
	var signed: URL {
		URL.documentsDirectory.appendingPathComponent("Signed")
	}
	
	/// Gives apps Signed directory with a UUID appending path
	func signed(_ uuid: String) -> URL {
		signed.appendingPathComponent(uuid)
	}
	
	/// Gives apps Unsigned directory
	var unsigned: URL {
		URL.documentsDirectory.appendingPathComponent("Unsigned")
	}
	
	/// Gives apps Unsigned directory with a UUID appending path
	func unsigned(_ uuid: String) -> URL {
		unsigned.appendingPathComponent(uuid)
	}
	
	/// Gives apps Certificates directory
	var certificates: URL {
		URL.documentsDirectory.appendingPathComponent("Certificates")
	}
	/// Gives apps Certificates directory with a UUID appending path
	func certificates(_ uuid: String) -> URL {
		certificates.appendingPathComponent(uuid)
	}
}
