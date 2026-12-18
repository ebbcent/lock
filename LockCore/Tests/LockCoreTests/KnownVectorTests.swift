import XCTest
@testable import LockCore

/// Vecteurs de test publiés, recopiés depuis leurs sources (voir DECISIONS.md).
final class KnownVectorTests: XCTestCase {

    // Source : draft-irtf-cfrg-xchacha-03, annexe A.3.1 (AEAD_XCHACHA20_POLY1305).
    func testXChaCha20Poly1305DraftVector() throws {
        let plaintext = Data(hex: """
            4c616469657320616e642047656e746c656d656e206f662074686520636c6173
            73206f66202739393a204966204920636f756c64206f6666657220796f75206f
            6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73
            637265656e20776f756c642062652069742e
            """)
        let aad = Data(hex: "50515253c0c1c2c3c4c5c6c7")
        let key = SecureBytes(copying: Data(hex: "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"))
        let nonce = Data(hex: "404142434445464748494a4b4c4d4e4f5051525354555657")
        let expectedCiphertext = Data(hex: """
            bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb
            731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452
            2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9
            21f9664c97637da9768812f615c68b13b52e
            """)
        let expectedTag = Data(hex: "c0875924c1c7987947deafd8780acf49")

        let sealed = try AEAD.seal(SecureBytes(copying: plaintext), key: key, nonce: nonce, associatedData: aad)
        XCTAssertEqual(sealed.hex, (expectedCiphertext + expectedTag).hex)

        let opened = try AEAD.open(nonce + sealed, key: key, associatedData: aad)
        XCTAssertEqual(opened.unprotectedData(), plaintext)
    }

    // Source : libsodium, test/default/kdf_hkdf.c et kdf_hkdf.exp (branche stable,
    // commit 023f833ec9e4dc4c2104ac0d45071a0add715f4d) : IKM = 0..65, sel = ~i sur
    // 77 octets, contexte = i + 111 sur 88 octets avec context[0] = longueur.
    func testHKDFSHA256LibsodiumVector() throws {
        let ikm = SecureBytes(copying: Data((0..<66).map { UInt8($0) }))
        let salt = Data((0..<77).map { UInt8(truncatingIfNeeded: ~$0) })
        let prk = try HKDF.extract(salt: salt, inputKey: ikm)
        XCTAssertEqual(prk.unprotectedData().hex, "8c3725c0ea8e14106d8c342887ccd1218cc205acecd8095ae1efc099ec195e7e")

        let expected: [Int: String] = [
            4: "8e563a1b",
            16: "d2b38fe15e0f95bcff87822ff4df3d90",
            32: "24a79d4c0c69e0a524ca91f356e64ab40345973ba82ce68992dbdd16bf161cbe",
            42: "3817d2cf7b7c7c7bfe4ab51e9178343f31fa8eea20899ec96d21eebdbf55f44327e7dc23cf669e215c02",
        ]
        for (length, hex) in expected {
            var context = Data((0..<88).map { UInt8(truncatingIfNeeded: $0 + 111) })
            context[0] = UInt8(length)
            let output = try HKDF.expand(prk: prk, info: context, length: length)
            XCTAssertEqual(output.unprotectedData().hex, hex, "longueur \(length)")
        }
    }

    // Source : RFC 5869, annexe A.1 (cas de test 1, SHA-256).
    func testHKDFSHA256RFC5869Case1() throws {
        let ikm = SecureBytes(copying: Data(repeating: 0x0b, count: 22))
        let salt = Data(hex: "000102030405060708090a0b0c")
        let info = Data(hex: "f0f1f2f3f4f5f6f7f8f9")
        let prk = try HKDF.extract(salt: salt, inputKey: ikm)
        XCTAssertEqual(prk.unprotectedData().hex, "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5")
        let okm = try HKDF.expand(prk: prk, info: info, length: 42)
        XCTAssertEqual(
            okm.unprotectedData().hex,
            "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
        )
    }

    // Source : libsodium, test/default/pwhash_argon2id.c (tv, entrées 0 et 1) et
    // pwhash_argon2id.exp (lignes 1 et 2), même commit. libsodium ne garde que
    // les 16 premiers octets du sel fourni en hexadécimal.
    func testArgon2idLibsodiumVectors() throws {
        struct Vector {
            let password: String, salt: String, outputLength: Int
            let opsLimit: UInt64, memLimit: UInt64, expected: String
        }
        let vectors = [
            Vector(
                password: "a347ae92bce9f80f6f595a4480fc9c2fe7e7d7148d371e9487d75f5c23008ffae065577a928febd9b1973a5a95073acdbeb6a030cfc0d79caa2dc5cd011cef02c08da232d76d52dfbca38ca8dcbd665b17d1665f7cf5fe59772ec909733b24de97d6f58d220b20c60d7c07ec1fd93c52c31020300c6c1facd77937a597c7a6",
                salt: "5541fbc995d5c197ba290346d2c559de",
                outputLength: 155, opsLimit: 5, memLimit: 7_256_678,
                expected: "18acec5d6507739f203d1f5d9f1d862f7c2cdac4f19d2bdff64487e60d969e3ced615337b9eec6ac4461c6ca07f0939741e57c24d0005c7ea171a0ee1e7348249d135b38f222e4dad7b9a033ed83f5ca27277393e316582033c74affe2566a2bea47f91f0fd9fe49ece7e1f79f3ad6e9b23e0277c8ecc4b313225748dd2a80f5679534a0700e246a79a49b3f74eb89ec6205fe1eeb941c73b1fcf1"
            ),
            Vector(
                password: "e125cee61c8cb7778d9e5ad0a6f5d978ce9f84de213a8556d9ffe202020ab4a6ed9074a4eb3416f9b168f137510f3a30b70b96cbfa219ff99f6c6eaffb15c06b60e00cc2890277f0fd3c622115772f7048adaebed86e",
                salt: "f1192dd5dc2368b9cd421338b2243345",
                outputLength: 250, opsLimit: 4, memLimit: 7_849_083,
                expected: "26bab5f101560e48c711da4f05e81f5a3802b7a93d5155b9cab153069cc42b8e9f910bfead747652a0708d70e4de0bada37218bd203a1201c36b42f9a269b675b1f30cfc36f35a3030e9c7f57dfba0d341a974c1886f708c3e8297efbfe411bb9d51375264bd7c70d57a8a56fc9de2c1c97c08776803ec2cd0140bba8e61dc0f4ad3d3d1a89b4b710af81bfe35a0eea193e18a6da0f5ec05542c9eefc4584458e1da715611ba09617384748bd43b9bf1f3a6df4ecd091d0875e08d6e2fd8a5c7ce08904b5160cd38167b76ec76ef2d310049055a564da23d4ebd2b87e421cc33c401e12d5cd8d936c9baf75ebdfb557d342d2858fc781da31860"
            ),
        ]
        for (index, vector) in vectors.enumerated() {
            let output = try PasswordKDF.deriveKeyUnchecked(
                password: SecureBytes(copying: Data(hex: vector.password)),
                salt: Data(hex: vector.salt),
                parameters: Argon2idParameters(opsLimit: vector.opsLimit, memLimitBytes: vector.memLimit),
                length: vector.outputLength
            )
            XCTAssertEqual(output.unprotectedData().hex, vector.expected, "vecteur \(index)")
        }
    }
}
