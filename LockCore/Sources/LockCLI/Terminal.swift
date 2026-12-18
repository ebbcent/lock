import Foundation
import LockCore
#if canImport(Darwin)
import Darwin
#endif

/// Saisie au terminal, sans écho, directement dans une mémoire protégée.
/// Le texte saisi ne passe jamais par une `String` Swift.
enum Terminal {
    static let maxSecretLength = 4096

    /// Réglages du terminal à restaurer si l'utilisateur interrompt la saisie (Ctrl-C).
    fileprivate static var savedSettings: termios?
    fileprivate static var ttyDescriptor: Int32 = -1

    static var stdinIsTerminal: Bool { isatty(STDIN_FILENO) == 1 }

    /// Lit une ligne sur /dev/tty avec l'écho désactivé.
    static func readHidden(prompt: String) throws -> SecureBytes {
        let descriptor = open("/dev/tty", O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { throw CLIError.noTerminal }
        defer { close(descriptor) }

        writeString(prompt, to: descriptor)
        var original = termios()
        guard tcgetattr(descriptor, &original) == 0 else { throw CLIError.noTerminal }
        var hidden = original
        hidden.c_lflag &= ~tcflag_t(ECHO | ECHONL)
        savedSettings = original
        ttyDescriptor = descriptor
        signal(SIGINT, restoreAndExit)
        signal(SIGTERM, restoreAndExit)
        guard tcsetattr(descriptor, TCSAFLUSH, &hidden) == 0 else { throw CLIError.noTerminal }
        defer {
            var restore = original
            tcsetattr(descriptor, TCSAFLUSH, &restore)
            savedSettings = nil
            signal(SIGINT, SIG_DFL)
            signal(SIGTERM, SIG_DFL)
            writeString("\n", to: descriptor)
        }
        return try readLine(from: descriptor)
    }

    /// Lit une ligne sur l'entrée standard (mode `--password-stdin`).
    static func readLineFromStdin() throws -> SecureBytes {
        try readLine(from: STDIN_FILENO)
    }

    /// Lit octet par octet jusqu'au saut de ligne, sans tampon intermédiaire,
    /// pour que la suite de l'entrée standard reste lisible ensuite.
    private static func readLine(from descriptor: Int32) throws -> SecureBytes {
        let buffer = SecureBytes(count: maxSecretLength)
        var length = 0
        var byte: UInt8 = 0
        while true {
            let result = read(descriptor, &byte, 1)
            if result < 0 {
                if errno == EINTR { continue }
                throw LockError.io(errno)
            }
            if result == 0 || byte == UInt8(ascii: "\n") { break }
            guard length < maxSecretLength else { throw CLIError.inputTooLong }
            buffer.withUnsafeMutableBytes { $0[length] = byte }
            length += 1
        }
        byte = 0
        // Retire un éventuel retour chariot final (saisie venant de Windows).
        if length > 0, buffer.withUnsafeBytes({ $0[length - 1] }) == UInt8(ascii: "\r") { length -= 1 }
        return buffer.withUnsafeBytes { SecureBytes(copying: UnsafeRawBufferPointer(rebasing: $0[0..<length])) }
    }

    static func writeString(_ text: String, to descriptor: Int32) {
        var bytes = Array(text.utf8)
        _ = write(descriptor, &bytes, bytes.count)
    }

    static func printError(_ text: String) {
        writeString(text + "\n", to: STDERR_FILENO)
    }

    /// Question oui / non posée sur /dev/tty.
    static func confirm(_ question: String) -> Bool {
        let descriptor = open("/dev/tty", O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        writeString(question + " (oui/non) ", to: descriptor)
        var answer = [UInt8]()
        var byte: UInt8 = 0
        while read(descriptor, &byte, 1) == 1, byte != UInt8(ascii: "\n") { answer.append(byte) }
        let text = String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .whitespaces).lowercased()
        return text == "oui" || text == "o"
    }
}

/// Gestionnaire de signal : rétablit l'écho du terminal puis quitte.
private func restoreAndExit(_ signalNumber: Int32) {
    if var settings = Terminal.savedSettings {
        tcsetattr(Terminal.ttyDescriptor, TCSAFLUSH, &settings)
    }
    _exit(130)
}
