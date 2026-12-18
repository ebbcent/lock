import Foundation

/// Type d'élément du coffre : les trois espaces de l'application.
public enum ItemKind: String, Codable, CaseIterable {
    case document
    case secret
    case note

    public var label: String {
        switch self {
        case .document: return "Document"
        case .secret: return "Secret"
        case .note: return "Note"
        }
    }
}

/// Métadonnées d'un élément. Elles ne sont jamais écrites en clair :
/// elles vivent dans l'index chiffré.
public struct VaultItem: Codable, Equatable, Identifiable {
    /// 32 octets aléatoires en hexadécimal ; nomme aussi le fichier chiffré.
    public let id: String
    public var kind: ItemKind
    public var name: String
    public var tags: [String]
    /// Nom du fichier d'origine (documents), pour proposer un nom à l'extraction.
    public var originalFilename: String?
    public let created: Date
    public var modified: Date
    /// Taille du contenu en clair, en octets.
    public var size: Int64

    var fileID: Data { Data(hexString: id) ?? Data() }

    /// L'identifiant sert à construire un chemin : on n'accepte que 64
    /// caractères hexadécimaux minuscules (aucun « / », aucun « .. »).
    var hasValidID: Bool {
        id.count == 64 && id.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

/// Index du coffre, chiffré dans `index.enc`.
public struct VaultIndex: Codable, Equatable {
    public static let currentFormatVersion = 1
    public var formatVersion: Int
    public var items: [VaultItem]

    static let empty = VaultIndex(formatVersion: currentFormatVersion, items: [])
}

extension Data {
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    var hexString: String {
        let digits = Array("0123456789abcdef")
        var output = ""
        output.reserveCapacity(count * 2)
        for byte in self {
            output.append(digits[Int(byte >> 4)])
            output.append(digits[Int(byte & 0x0F)])
        }
        return output
    }
}
